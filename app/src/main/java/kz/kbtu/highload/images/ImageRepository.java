package kz.kbtu.highload.images;

import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Repository;

import java.sql.Timestamp;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import java.util.UUID;

/**
 * All SQL lives here, written by hand so that every statement can be EXPLAIN ANALYZE'd 1:1
 * (the same text is in db/sql/explain_*.sql).
 */
@Repository
public class ImageRepository {

    private static final String COLS =
            "id, owner_id, s3_key, content_type, size_bytes, width, height, created_at";

    private static final RowMapper<Image> MAPPER = (rs, i) -> new Image(
            rs.getString("id"),
            rs.getLong("owner_id"),
            "/cdn/" + rs.getString("s3_key"),
            rs.getString("content_type"),
            rs.getInt("size_bytes"),
            rs.getInt("width"),
            rs.getInt("height"),
            rs.getTimestamp("created_at").toInstant());

    private final JdbcTemplate primary;
    private final JdbcTemplate read;
    private final String table;
    private final boolean partitioned;

    public ImageRepository(@Qualifier("primaryJdbc") JdbcTemplate primary,
                           @Qualifier("readJdbc") JdbcTemplate read,
                           AppProperties props) {
        this.primary = primary;
        this.read = read;
        this.partitioned = props.partitioned();
        this.table = partitioned ? "images_p" : "images";
    }

    // ---------- reads ----------

    public Optional<Image> findReady(String id, boolean fromPrimary) {
        JdbcTemplate jdbc = fromPrimary ? primary : read;
        List<Image> rows = jdbc.query(
                "SELECT " + COLS + " FROM " + table + " WHERE id = ? AND status = 'READY'",
                MAPPER, id);
        return rows.stream().findFirst();
    }

    /** Baseline: LIMIT/OFFSET. Cost grows linearly with the offset (rows are read and thrown away). */
    public List<Image> listByOwnerOffset(long ownerId, int offset, int limit) {
        return read.query(
                "SELECT " + COLS + " FROM " + table +
                " WHERE owner_id = ? AND status = 'READY'" +
                " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
                MAPPER, ownerId, limit, offset);
    }

    /** Tuned: keyset. Constant cost per page - the index is entered right at the cursor position. */
    public List<Image> listByOwnerKeyset(long ownerId, Cursor.Keyset after, int limit) {
        if (after == null) {
            return read.query(
                    "SELECT " + COLS + " FROM " + table +
                    " WHERE owner_id = ? AND status = 'READY'" +
                    " ORDER BY created_at DESC, id DESC LIMIT ?",
                    MAPPER, ownerId, limit);
        }
        return read.query(
                "SELECT " + COLS + " FROM " + table +
                " WHERE owner_id = ? AND status = 'READY' AND (created_at, id) < (?, ?)" +
                " ORDER BY created_at DESC, id DESC LIMIT ?",
                MAPPER, ownerId, Timestamp.from(after.createdAt()), after.id(), limit);
    }

    // ---------- writes (always primary, inside the caller's transaction) ----------

    /** Idempotency lookup. On the plain schema this hits images.upload_key (unique index after tuning). */
    public Optional<String> findIdByUploadKey(UUID uploadKey) {
        String sql = partitioned
                ? "SELECT image_id FROM image_uploads WHERE upload_key = ?"
                : "SELECT id FROM images WHERE upload_key = ?";
        return primary.queryForList(sql, String.class, uploadKey).stream().findFirst();
    }

    /**
     * Partitioned schema only: a UNIQUE constraint on a partitioned table must contain the partition key,
     * so global uniqueness of upload_key is enforced in a small separate table.
     * Returns false if the key was already used.
     */
    public boolean claimUploadKey(UUID uploadKey, String imageId) {
        return primary.update(
                "INSERT INTO image_uploads (upload_key, image_id) VALUES (?, ?) ON CONFLICT DO NOTHING",
                uploadKey, imageId) == 1;
    }

    public Instant insert(String id, long ownerId, String contentType, int sizeBytes,
                          int width, int height, UUID uploadKey) {
        return primary.queryForObject(
                "INSERT INTO " + table +
                " (id, owner_id, s3_key, content_type, size_bytes, width, height, status, upload_key, created_at)" +
                " VALUES (?, ?, ?, ?, ?, ?, ?, 'READY', ?, now()) RETURNING created_at",
                (rs, i) -> rs.getTimestamp(1).toInstant(),
                id, ownerId, "img/" + id + extension(contentType), contentType, sizeBytes, width, height, uploadKey);
    }

    public boolean softDelete(String id) {
        return primary.update(
                "UPDATE " + table + " SET status = 'DELETED', deleted_at = now()" +
                " WHERE id = ? AND status <> 'DELETED'", id) > 0;
    }

    private static String extension(String contentType) {
        return switch (contentType) {
            case "image/png" -> ".png";
            case "image/webp" -> ".webp";
            default -> ".jpg";
        };
    }
}
