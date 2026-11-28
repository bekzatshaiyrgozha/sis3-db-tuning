-- Step 1: indexes derived from the access patterns of SIS #1.
-- (In production: CREATE INDEX CONCURRENTLY so writes are not blocked; plain CREATE here for speed.)
\timing on

-- GET /users/{id}/images  ->  WHERE owner_id = ? AND status = 'READY' ORDER BY created_at DESC, id DESC
--   * equality column first, then the sort columns -> no Sort node, the index already returns the order;
--   * id as tie-breaker makes the order total, required for keyset pagination;
--   * partial (status = 'READY'): DELETED/PENDING rows (5%) are never listed, so they are not indexed.
--   Not covering (no INCLUDE): the API returns all columns, a covering index would almost double in size
--   for 20 heap fetches per page.
CREATE INDEX IF NOT EXISTS images_owner_created_idx
    ON images (owner_id, created_at, id) WHERE status = 'READY';

-- POST /images with Idempotency-Key  ->  WHERE upload_key = ?
--   UNIQUE also closes the race of two concurrent retries with the same key (SIS #1 failure mode 4).
CREATE UNIQUE INDEX IF NOT EXISTS images_upload_key_uq
    ON images (upload_key);

-- Cleanup job (hourly)  ->  WHERE status = 'PENDING' AND created_at < now() - 1h
--   PENDING is 0.5% of rows, so a partial index is ~200x smaller than a full one on created_at.
CREATE INDEX IF NOT EXISTS images_pending_created_idx
    ON images (created_at) WHERE status = 'PENDING';

ANALYZE images;

SELECT indexrelname AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_stat_user_indexes WHERE relname = 'images' ORDER BY 1;
