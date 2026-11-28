-- Retention: remove the oldest month of data. Plain table (DELETE) vs partitioned (DETACH + DROP).
-- Everything runs inside BEGIN ... ROLLBACK, so the dataset is not changed.
\pset pager off
\timing on

-- oldest *full* month of data (the very first partitions are empty / partial)
SELECT 'images_p_' || to_char(date_trunc('month', now() - interval '23 months'), 'YYYY_MM') AS oldest_part,
       date_trunc('month', now() - interval '23 months') AS lo,
       date_trunc('month', now() - interval '22 months') AS hi \gset
SELECT count(*) AS rows_in_oldest_month FROM :oldest_part;


\echo '=== plain table: DELETE one month'
SELECT pg_current_wal_lsn() AS wal0 \gset
BEGIN;
DELETE FROM images WHERE created_at >= :'lo'::timestamptz AND created_at < :'hi'::timestamptz;
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'wal0')) AS wal_written_by_delete;
ROLLBACK;

\echo '=== partitioned: DETACH + DROP one partition'
SELECT pg_current_wal_lsn() AS wal0 \gset
BEGIN;
ALTER TABLE images_p DETACH PARTITION :oldest_part;
DROP TABLE :oldest_part;
SELECT pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), :'wal0')) AS wal_written_by_drop;
ROLLBACK;
