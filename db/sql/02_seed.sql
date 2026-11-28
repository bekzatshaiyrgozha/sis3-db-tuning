-- Usage: psql -v rows=2000000 -v owners=10000 -f 02_seed.sql
--
-- Distribution (from SIS #1 workload):
--   * owners are skewed: owner_id = 1 + floor(owners * u^2)
--       owner 1    -> ~1% of all rows (~20k images, "power user")
--       owner 5000 -> ~140 images (typical user)
--   * status: 95% READY, 4.5% DELETED, 0.5% PENDING (abandoned uploads for the cleanup job)
--   * created_at uniform over the last 2 years
\timing on

INSERT INTO images (id, owner_id, created_at, deleted_at, upload_key, size_bytes, width, height,
                    status, content_type, s3_key)
SELECT id,
       owner_id,
       created_at,
       CASE WHEN status = 'DELETED' THEN created_at + interval '1 day' END,
       gen_random_uuid(),
       size_bytes, width, height,
       status,
       content_type,
       'img/' || id || CASE content_type WHEN 'image/png' THEN '.png'
                                         WHEN 'image/webp' THEN '.webp'
                                         ELSE '.jpg' END
FROM (
    SELECT gen_id()                                                   AS id,
           1 + floor(:owners * power(random(), 2))::bigint            AS owner_id,
           now() - random() * interval '730 days'                     AS created_at,
           (50000 + random() * 900000)::int                           AS size_bytes,
           (400 + random() * 3600)::int                               AS width,
           (300 + random() * 2700)::int                               AS height,
           CASE WHEN r < 0.95 THEN 'READY'
                WHEN r < 0.995 THEN 'DELETED'
                ELSE 'PENDING' END                                    AS status,
           (ARRAY['image/jpeg', 'image/png', 'image/webp'])[1 + floor(random() * 3)::int] AS content_type
    FROM (SELECT random() AS r FROM generate_series(1, :rows)) g
) s
ON CONFLICT (id) DO NOTHING;

VACUUM ANALYZE images;

SELECT count(*) AS rows,
       pg_size_pretty(pg_table_size('images'))          AS table_size,
       pg_size_pretty(pg_indexes_size('images'))        AS index_size
FROM images;
