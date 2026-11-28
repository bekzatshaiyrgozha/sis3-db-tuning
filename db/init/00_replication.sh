#!/bin/bash
# Runs once on the primary at first start (docker-entrypoint-initdb.d).
set -euo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<-SQL
  CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD 'replpass';
  CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
SQL

# Allow streaming replication connections from the docker network.
echo "host replication replicator all scram-sha-256" >> "$PGDATA/pg_hba.conf"
