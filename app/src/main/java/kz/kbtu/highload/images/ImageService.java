package kz.kbtu.highload.images;

import org.springframework.dao.DuplicateKeyException;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.UUID;

@Service
public class ImageService {

    private static final char[] ALPHABET =
            "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".toCharArray();
    private static final SecureRandom RND = new SecureRandom();

    private final ImageRepository repo;
    private final TransactionTemplate tx;
    private final AppProperties props;

    public ImageService(ImageRepository repo, TransactionTemplate writeTx, AppProperties props) {
        this.repo = repo;
        this.tx = writeTx;
        this.props = props;
    }

    public record Created(Image image, boolean replayed) {}

    public record Page(List<Image> items, String nextCursor) {}

    /**
     * Read from the replica; on a miss fall back to the primary once.
     * A miss on the replica can be replication lag right after an upload (read-your-writes),
     * so "not found" is only trusted when the primary agrees. Misses are rare (bots are
     * rate-limited / negative-cached in front of us, SIS #1), so the extra query is cheap.
     */
    public Optional<Image> get(String id) {
        Optional<Image> img = repo.findReady(id, false);
        if (img.isEmpty() && props.readReplica()) {
            img = repo.findReady(id, true);
        }
        return img;
    }

    public Page list(long ownerId, String rawCursor, int limit) {
        Cursor cursor = Cursor.decode(rawCursor);
        List<Image> rows;
        if (props.keyset()) {
            if (cursor != null && !(cursor instanceof Cursor.Keyset)) {
                throw new Cursor.BadCursorException();
            }
            rows = repo.listByOwnerKeyset(ownerId, (Cursor.Keyset) cursor, limit + 1);
        } else {
            int offset = switch (cursor) {
                case null -> 0;
                case Cursor.Offset o -> o.offset();
                default -> throw new Cursor.BadCursorException();
            };
            rows = repo.listByOwnerOffset(ownerId, offset, limit + 1);
            if (rows.size() > limit) {
                return new Page(rows.subList(0, limit), Cursor.encode(new Cursor.Offset(offset + limit)));
            }
            return new Page(rows, null);
        }
        if (rows.size() > limit) {
            List<Image> page = new ArrayList<>(rows.subList(0, limit));
            Image last = page.getLast();
            return new Page(page, Cursor.encode(new Cursor.Keyset(last.createdAt(), last.id())));
        }
        return new Page(rows, null);
    }

    /** POST with Idempotency-Key: a retry with the same key returns the same image, never a duplicate row. */
    public Created create(long ownerId, String contentType, int sizeBytes, int width, int height, UUID uploadKey) {
        try {
            return tx.execute(s -> doCreate(ownerId, contentType, sizeBytes, width, height, uploadKey));
        } catch (DuplicateKeyException race) {
            // Two concurrent requests with the same key on the plain schema: the unique index decided, read the winner.
            String id = repo.findIdByUploadKey(uploadKey).orElseThrow();
            return new Created(repo.findReady(id, true).orElseThrow(), true);
        }
    }

    private Created doCreate(long ownerId, String contentType, int sizeBytes, int width, int height, UUID key) {
        String id = newId();
        if (props.partitioned()) {
            if (!repo.claimUploadKey(key, id)) {
                String existing = repo.findIdByUploadKey(key).orElseThrow();
                return new Created(repo.findReady(existing, true).orElseThrow(), true);
            }
        } else {
            Optional<String> existing = repo.findIdByUploadKey(key);
            if (existing.isPresent()) {
                return new Created(repo.findReady(existing.get(), true).orElseThrow(), true);
            }
        }
        var createdAt = repo.insert(id, ownerId, contentType, sizeBytes, width, height, key);
        return new Created(new Image(id, ownerId, "/cdn/img/" + id, contentType, sizeBytes, width, height, createdAt), false);
    }

    public boolean delete(String id) {
        return repo.softDelete(id);
    }

    private static String newId() {
        char[] c = new char[8];
        for (int i = 0; i < c.length; i++) {
            c[i] = ALPHABET[RND.nextInt(ALPHABET.length)];
        }
        return new String(c);
    }
}
