# SIS #3: Database tuning for the Image Hosting metadata service

**Shaiyrgozha Bekzat, 23B031482. Backend for Highloaded Environment, Fall 2026**

This SIS builds on SIS #1 (Image Hosting design: 2,000 RPS reads, 50 RPS uploads, 20M files, p99 metadata < 100 ms, read-heavy 40:1).
This repo implements the metadata service (Java 21, Spring Boot, JdbcTemplate, PostgreSQL 16) and tunes its database step by step.
Every step has a before/after measurement: **EXPLAIN ANALYZE** per query, then a **k6** load test with **p95/p99**.

## Contents

| Path | What |
|---|---|
| `app/` | Spring Boot service: `POST /api/v1/images` (Idempotency-Key), `GET /api/v1/images/{id}`, `GET /api/v1/users/{id}/images?cursor=&limit=`, `DELETE /api/v1/images/{id}` |
| `docker-compose.yml` | PostgreSQL primary + async streaming replica + PgBouncer + app, each with its own CPU/RAM limits |
| `db/sql/01_schema.sql`, `02_seed.sql` | SIS #1 entity model and the generator for 2M rows |
| `db/sql/10_indexes.sql` | step 1 indexes, with the reasoning for each one |
| `db/sql/20_partitioning.sql` | step 3 monthly RANGE partitioning |
| `db/sql/30_explain.sql`, `40_retention.sql` | EXPLAIN ANALYZE for every query the service runs, plus the retention experiment |
| `bench/k6/workload.js` | mixed open-model workload (constant arrival rate) |
| `scripts/` | `setup.sh` (schema+seed+replica), `explain.sh`, `step.sh <step>` (configure, restart, warm up, measure) |
| `results/` | raw output: `explain/*.txt`, `k6/*.json`, `pgss/*.txt` (pg_stat_statements per run), `stats-*.txt` (docker stats) |

## How to reproduce

```bash
docker compose build app
scripts/setup.sh 2000000 10000        # schema, 2M rows, partitioned copy, replica, k6 sample
scripts/explain.sh                    # results/explain/*
for s in s0-baseline s1-indexes s2-keyset s3-partitioned s4-replica; do
  scripts/step.sh $s RATE_GET=200 RATE_LIST=1 RATE_POST=3
done
```

## Test environment and dataset

* MacBook (Apple Silicon, 8 cores, 8 GB RAM), Docker with 4 GB RAM. Limits: primary **2 CPU / 1 GB**, replica **2 CPU / 1 GB**, app **2 CPU / 768 MB**.
  The limits make one laptop behave like separate hosts. Without them the replica would share the primary's cores.
* PostgreSQL 16. These settings are the same for every step: `shared_buffers=256MB`, `effective_cache_size=768MB`, `work_mem=8MB`, `random_page_cost=1.1` (SSD).
* **2,000,000 images**, 10,000 owners with skew `owner = 1 + floor(10000·u²)`. Owner 1 is a "power user" with about 20k images. Owner 5000 is a typical user with about 140 images.
  Status split: 95% READY, 4.5% DELETED, 0.5% PENDING. created_at is uniform over 2 years. Table 257 MB.
  SIS #1 target is 20M rows (about 10x this). Every seq-scan number below grows linearly with that, and every index number grows only logarithmically.
* Workload (k6, open model, so coordinated omission is avoided): `GET /images/{id}` 200 req/s; list sessions 1/s, where 60% read page 1, 30% read 2–5 pages and 10% scroll 10–40 pages; uploads 3/s, of which 5% are retries with the same Idempotency-Key.
  Warm-up 10 s, then a 30 s measured run. The same load is used for every step.

## 1. EXPLAIN ANALYZE: before / after (2M rows, warm cache)

Full plans: `results/explain/before-no-indexes.txt`, `after-indexes.txt`, `after-partitioned.txt`.

| Query (service code path) | Before: PK only | After: indexes (plain) | After: partitioned | Why |
|---|---|---|---|---|
| Q1 `GET /images/{id}` | 0.03 ms, PK Index Scan | 0.02 ms | **1.4 ms**, Append over 29 partitions | PK is `(id, created_at)`, so with no created_at in the query every partition's index is probed |
| Q2 list, typical owner, page 1 | 55 ms, Parallel Seq Scan + top-N sort | **0.57 ms**, Index Scan Backward, no Sort | 1.05 ms | equality `owner_id`, then sort columns `(created_at, id)`: the index already returns the order |
| Q3 list, power user, page 1 | 82 ms, Seq Scan | **0.33 ms** | 0.98 ms | same |
| Q4 list, power user, `OFFSET 10000` | 102 ms | **205 ms** (cold) / 22 ms (warm) | 22 ms | OFFSET still reads and discards 10,000 index entries and heap rows |
| Q5 list, power user, keyset at the same page | 83 ms | **0.09 ms** | 0.29 ms | `(created_at, id) < (?, ?)` enters the index right at the cursor, so it reads 21 rows on any page |
| Q6 idempotency lookup `upload_key` | 85 ms, Seq Scan | **0.34 ms**, unique index | **0.02 ms**, `image_uploads` PK | unique index; it also closes the race between concurrent retries |
| Q7 cleanup `PENDING > 1h` | 94 ms, Seq Scan + sort | **12 ms**, partial index | 2 ms | partial index on 0.5% of rows is 240 kB, against 77 MB for a full one |

Index sizes (`results/explain/index-sizes.txt`): owner/created_at partial 90 MB, upload_key unique 60 MB, pending partial **240 kB**, PK 77 MB.
The trade-off: the indexes cost about 150 MB of RAM/disk, and every INSERT updates 3 more B-trees. For a 40:1 read-heavy service that is the right trade.

### Retention: drop one month of data (`results/explain/retention.txt`, in BEGIN/ROLLBACK)

| | Time | WAL written |
|---|---|---|
| plain table: `DELETE ... WHERE created_at in month` (84,879 rows) | **1,576 ms** | **232 MB** (it also goes to the replica, and leaves dead tuples behind for VACUUM) |
| partitioned: `DETACH PARTITION` + `DROP TABLE` | **25 ms** | ~7 MB (catalog only) |

At SIS #1 scale (525M rows per year, about 44M per month) the DELETE would take minutes and produce about 120 GB of WAL. The DROP still takes milliseconds.

## 2. Load test: before / after, p95 / p99 (k6, same load every step)

Raw: `results/k6/<step>.json`, server-side per-query stats: `results/pgss/<step>.txt`, CPU: `results/stats-<step>.txt`.

| Step | GET by id p95 / p99 | List p95 / p99 | Upload p95 / p99 | Primary CPU | Errors |
|---|---|---|---|---|---|
| **s0 baseline**: PK only, OFFSET, all on primary | 41.9 / 70.4 ms | 371 / **545 ms** | 328 / **547 ms** | 72% | 0% |
| **s1 + indexes** | 3.1 / 9.1 ms | 13.5 / 16.6 ms | 18.1 / 34.1 ms | – | 0% |
| **s2 + keyset pagination** | **2.2 / 4.6 ms** | **8.9 / 12.5 ms** | **11.4 / 15.4 ms** | – | 0% |
| **s3 + monthly partitioning** | 2.9 / 8.3 ms | 25.4 / 36.5 ms | 16.4 / 42.7 ms | 12.7% | 0% |
| **s4 + read replica** | 3.3 / 12.3 ms | 25.0 / 52.4 ms | **12.0 / 18.1 ms** | **4.6%** (replica 11.3%) | 0% |

Load: about 205 req/s for 30 s, with 0 dropped iterations in every step, so the baseline was not saturated and the latencies are comparable.

### What each step gave, and why

1. **Indexes (s0 → s1): list p99 545 → 17 ms (32x), upload p99 547 → 34 ms (16x), GET by id p99 70 → 9 ms.**
   In the baseline every list request and every upload (idempotency check) was a parallel seq scan over 2M rows, about 80 ms of CPU on 3 processes each.
   They used up the primary's 2 cores, so even GET by id, a 0.03 ms PK lookup, waited in the CPU queue (p99 70 ms).
   With indexes each query reads a few pages, and the latency of the other queries recovers as well.
2. **Keyset (s1 → s2): list p99 16.6 → 12.5 ms.** 10% of sessions scroll 10–40 pages. With OFFSET, page N costs O(N·20) rows. With keyset every page costs the same (Q4 against Q5: 22 ms against 0.09 ms at page 500).
   At 20M rows and with power users it is the difference between a constant cost and one that grows linearly. The API contract (`cursor` → `nextCursor`) did not change.
3. **Partitioning (s2 → s3): latency got worse (list p99 12.5 → 36.5 ms, GET p99 4.6 → 8.3 ms). That is an honest cost, kept on purpose.**
   Queries without the partition key in WHERE (GET by id, list by owner) probe 29 partition indexes: Append / Merge Append.
   We keep it because the gain is operational, not latency: retention 1.6 s / 232 MB WAL against 25 ms; VACUUM on 1/29 of the data; old partitions are frozen once.
   A full table rewrite (any `ALTER` on 525M rows) becomes impossible otherwise.
   Next fix (not done here): put a time bucket into the id (e.g. 2 chars = month), so GET by id gets `created_at` bounds and prunes to 1 partition.
4. **Read replica (s3 → s4): primary CPU 12.7% → 4.6%; reads moved to the replica (11.3%). Upload p99 42.7 → 18.1 ms, because writes no longer compete with reads.**
   At this load read latency did not improve (list p99 52 ms, max 59 ms). The replica adds capacity, not speed. Reads can now scale by adding replicas (SIS #1: 2,000 RPS reads).
   Replication lag during the runs was about 0.1 ms (`pg_stat_replication.replay_lag`). Read-your-writes: `GET /images/{id}` that misses on the replica is retried once on the primary (`ImageService#get`), so a just-uploaded image never returns 404.
5. **Connection pooling.** HikariCP, 20 connections per pool, fixed size (`min-idle = max`), `connectionTimeout = 3 s`. Pool exhaustion gives a 503 (fail fast), not a hanging request.
   Sizing: about 2 × cores of the DB host = 4–8 active connections give full CPU. 20 per instance × 3 instances (SIS #1) = 60 < `max_connections` 200.
   With more instances (HPA in SIS #4) PgBouncer in transaction mode (in `docker-compose.yml`, step `s4-pgbouncer`) caps server connections at `DEFAULT_POOL_SIZE=20`, whatever the number of pods (configured, not benchmarked in this SIS).

## 3. Schema decisions

* Column order is fixed-width first (bigint, timestamptz, uuid, int), text last. This avoids alignment padding.
* `status` filter is in the partial indexes. DELETED/PENDING rows (5%) are never listed, so they are not indexed.
* The list index is not covering (no `INCLUDE`). The API returns all columns, so a covering index would almost double in size to save 20 heap fetches per page.
* Partitioned table: a UNIQUE constraint must contain the partition key, so the global idempotency key lives in the small `image_uploads(upload_key PK)` table, written in the same transaction (`INSERT ... ON CONFLICT DO NOTHING`).
* In production indexes are created with `CREATE INDEX CONCURRENTLY` (no write lock).

## Limitations

* One laptop: 30 s runs, 2M rows (not 20M), and all containers share one SSD. The absolute numbers are small, but the ratios and the plans are what matters.
* Replica gain is shown as primary CPU offload. A capacity test (higher RPS until p99 breaks, with and without the replica) is the next measurement, done together with the SIS #4 scale-out.

## AI usage

Claude (Anthropic) was used to generate the boilerplate (Spring Boot config, docker-compose, k6 script, seed SQL) and to help format the report.
The design decisions come from my SIS #1 design. All measurements were run locally and the numbers are copied from `results/`. I reviewed the code and the query plans.
