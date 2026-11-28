-- EXPLAIN ANALYZE of every query the service runs, with fixed parameters.
-- Usage: psql -v tbl=images -v uktbl=images -v ukcol=id -f 30_explain.sql
--        psql -v tbl=images_p -v uktbl=image_uploads -v ukcol=image_id -f 30_explain.sql
-- Parameters: owner 1 = power user (~20k images), owner 5000 = typical user (~140 images).
\pset pager off

-- deterministic parameters (same for every step)
SELECT id AS sample_id FROM images WHERE status = 'READY' ORDER BY id LIMIT 1 OFFSET 777 \gset
SELECT upload_key AS sample_uk FROM images ORDER BY id LIMIT 1 OFFSET 1234 \gset
SELECT created_at AS cur_ts, id AS cur_id FROM images
 WHERE owner_id = 1 AND status = 'READY' ORDER BY created_at DESC, id DESC LIMIT 1 OFFSET 9999 \gset

\echo '=== Q1 GET /images/{id}'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT id, owner_id, s3_key, content_type, size_bytes, width, height, created_at
FROM :tbl WHERE id = :'sample_id' AND status = 'READY';

\echo '=== Q2 list, typical owner (5000), first page'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT id, owner_id, s3_key, content_type, size_bytes, width, height, created_at
FROM :tbl WHERE owner_id = 5000 AND status = 'READY'
ORDER BY created_at DESC, id DESC LIMIT 21 OFFSET 0;

\echo '=== Q3 list, power user (1), first page'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT id, owner_id, s3_key, content_type, size_bytes, width, height, created_at
FROM :tbl WHERE owner_id = 1 AND status = 'READY'
ORDER BY created_at DESC, id DESC LIMIT 21 OFFSET 0;

\echo '=== Q4 list, power user (1), page 500 via OFFSET 10000'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT id, owner_id, s3_key, content_type, size_bytes, width, height, created_at
FROM :tbl WHERE owner_id = 1 AND status = 'READY'
ORDER BY created_at DESC, id DESC LIMIT 21 OFFSET 10000;

\echo '=== Q5 list, power user (1), page 500 via keyset cursor'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT id, owner_id, s3_key, content_type, size_bytes, width, height, created_at
FROM :tbl WHERE owner_id = 1 AND status = 'READY'
  AND (created_at, id) < (:'cur_ts'::timestamptz, :'cur_id')
ORDER BY created_at DESC, id DESC LIMIT 21;

\echo '=== Q6 idempotency lookup by upload_key'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT :ukcol FROM :uktbl WHERE upload_key = :'sample_uk';

\echo '=== Q7 cleanup job: abandoned PENDING uploads'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, SUMMARY ON)
SELECT id FROM :tbl WHERE status = 'PENDING' AND created_at < now() - interval '1 hour'
ORDER BY created_at LIMIT 1000;
