-- Back to the baseline: primary key only.
DROP INDEX IF EXISTS images_owner_created_idx;
DROP INDEX IF EXISTS images_upload_key_uq;
DROP INDEX IF EXISTS images_pending_created_idx;
ANALYZE images;
