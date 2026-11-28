-- Entity model from SIS #1 ("Image"), plain (non-partitioned) table.
-- Baseline = what an ORM would generate: primary key only, no secondary indexes.
--
-- Column order is "fixed-width first, varlena last" (bigint/timestamptz/uuid/int, then text):
-- avoids alignment padding between columns, ~8-16 B per row saved on 2M+ rows.

DROP TABLE IF EXISTS images CASCADE;

CREATE TABLE images (
    id           varchar(8)  NOT NULL,
    owner_id     bigint      NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now(),
    deleted_at   timestamptz,
    upload_key   uuid        NOT NULL,           -- Idempotency-Key of the upload
    size_bytes   integer     NOT NULL,
    width        integer     NOT NULL,
    height       integer     NOT NULL,
    status       text        NOT NULL CHECK (status IN ('PENDING', 'READY', 'DELETED')),
    content_type text        NOT NULL,
    s3_key       text        NOT NULL,
    CONSTRAINT images_pkey PRIMARY KEY (id)
);

-- 8-char base62 id (62^8 = 2.2e14 ids), same format as the Java service generates.
CREATE OR REPLACE FUNCTION gen_id() RETURNS varchar AS $$
DECLARE
    chars constant text := '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';
    r text := '';
BEGIN
    FOR i IN 1..8 LOOP
        r := r || substr(chars, 1 + floor(random() * 62)::int, 1);
    END LOOP;
    RETURN r;
END
$$ LANGUAGE plpgsql VOLATILE;
