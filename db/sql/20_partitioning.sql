-- Step 3: RANGE partitioning by created_at, one partition per month.
--
-- Why by time: SIS #1 estimates ~525M new rows per year. With monthly partitions
--   * retention / purge of old data = DETACH + DROP a partition (metadata-only) instead of a huge DELETE
--     that writes WAL for every row, bloats the table and needs VACUUM;
--   * autovacuum works on ~1/24 of the data at a time, old partitions are frozen once and never touched again;
--   * the hourly cleanup job (created_at < now() - 1h) only touches partitions whose bounds match.
-- Cost (measured in the report):
--   * PK / UNIQUE must include the partition key -> PK is (id, created_at), and
--     GET by id without created_at has to probe the index of every partition;
--   * global uniqueness of upload_key cannot be a constraint on images_p -> separate table image_uploads.
\timing on

DROP TABLE IF EXISTS images_p CASCADE;
DROP TABLE IF EXISTS image_uploads;

CREATE TABLE images_p (
    id           varchar(8)  NOT NULL,
    owner_id     bigint      NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz,
    upload_key   uuid        NOT NULL,
    size_bytes   integer     NOT NULL,
    width        integer     NOT NULL,
    height       integer     NOT NULL,
    status       text        NOT NULL CHECK (status IN ('PENDING', 'READY', 'DELETED')),
    content_type text        NOT NULL,
    s3_key       text        NOT NULL,
    CONSTRAINT images_p_pkey PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

-- 25 months back + 3 months ahead (a real system creates future partitions from a cron job / pg_partman).
DO $$
DECLARE
    m timestamptz := date_trunc('month', now() - interval '25 months');
BEGIN
    WHILE m < date_trunc('month', now() + interval '3 months') LOOP
        EXECUTE format('CREATE TABLE %I PARTITION OF images_p FOR VALUES FROM (%L) TO (%L)',
                       'images_p_' || to_char(m, 'YYYY_MM'), m, m + interval '1 month');
        m := m + interval '1 month';
    END LOOP;
END $$;
CREATE TABLE images_p_default PARTITION OF images_p DEFAULT;

-- Global idempotency table, small (uuid + id + ts), TTL-able by created_at.
CREATE TABLE image_uploads (
    upload_key uuid        PRIMARY KEY,
    image_id   varchar(8)  NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- Load first, index after (faster than maintaining indexes row by row).
INSERT INTO images_p (id, owner_id, created_at, deleted_at, upload_key, size_bytes, width, height,
                      status, content_type, s3_key)
SELECT id, owner_id, created_at, deleted_at, upload_key, size_bytes, width, height,
       status, content_type, s3_key
FROM images;

INSERT INTO image_uploads (upload_key, image_id, created_at)
SELECT upload_key, id, created_at FROM images;

-- Same index design as step 1; created on the parent -> propagated to every partition.
CREATE INDEX images_p_owner_created_idx ON images_p (owner_id, created_at, id) WHERE status = 'READY';
CREATE INDEX images_p_pending_created_idx ON images_p (created_at) WHERE status = 'PENDING';

VACUUM ANALYZE images_p;
VACUUM ANALYZE image_uploads;

SELECT count(*) AS partitions FROM pg_inherits WHERE inhparent = 'images_p'::regclass;
SELECT pg_size_pretty(sum(pg_table_size(inhrelid)))   AS table_size,
       pg_size_pretty(sum(pg_indexes_size(inhrelid))) AS index_size
FROM pg_inherits WHERE inhparent = 'images_p'::regclass;
