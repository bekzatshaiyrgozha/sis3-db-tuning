package kz.kbtu.highload.images;

import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.jdbc.CannotGetJdbcConnectionException;
import org.springframework.web.bind.annotation.*;

import java.util.Map;
import java.util.Set;
import java.util.UUID;

/** API contract from SIS #1 (metadata part; the file itself goes to S3/CDN and is out of scope here). */
@RestController
@RequestMapping("/api/v1")
public class ImageController {

    private static final Set<String> TYPES = Set.of("image/jpeg", "image/png", "image/webp");
    private static final int MAX_SIZE = 10 * 1024 * 1024;

    private final ImageService service;

    public ImageController(ImageService service) {
        this.service = service;
    }

    public record CreateRequest(String contentType, int sizeBytes, int width, int height) {}

    @PostMapping("/images")
    public ResponseEntity<?> create(@RequestHeader("X-User-Id") long ownerId,
                                    @RequestHeader("Idempotency-Key") UUID key,
                                    @RequestBody CreateRequest req) {
        if (!TYPES.contains(req.contentType()) || req.sizeBytes() <= 0 || req.sizeBytes() > MAX_SIZE) {
            return ResponseEntity.badRequest().body(Map.of("error", "unsupported type or size"));
        }
        var res = service.create(ownerId, req.contentType(), req.sizeBytes(), req.width(), req.height(), key);
        return ResponseEntity.status(res.replayed() ? HttpStatus.OK : HttpStatus.CREATED)
                .body(Map.of("id", res.image().id(), "url", res.image().url()));
    }

    @GetMapping("/images/{id}")
    public ResponseEntity<Image> get(@PathVariable String id) {
        return service.get(id).map(ResponseEntity::ok).orElse(ResponseEntity.notFound().build());
    }

    @GetMapping("/users/{ownerId}/images")
    public ImageService.Page list(@PathVariable long ownerId,
                                  @RequestParam(required = false) String cursor,
                                  @RequestParam(defaultValue = "20") int limit) {
        return service.list(ownerId, cursor, Math.clamp(limit, 1, 100));
    }

    @DeleteMapping("/images/{id}")
    public ResponseEntity<Void> delete(@PathVariable String id) {
        return service.delete(id) ? ResponseEntity.noContent().build() : ResponseEntity.notFound().build();
    }

    @ExceptionHandler(Cursor.BadCursorException.class)
    public ResponseEntity<Map<String, String>> badCursor() {
        return ResponseEntity.badRequest().body(Map.of("error", "invalid cursor"));
    }

    /** Pool exhausted / DB down -> 503 quickly, not a hanging request (SIS #1 failure modes). */
    @ExceptionHandler({CannotGetJdbcConnectionException.class, DataAccessResourceFailureException.class})
    public ResponseEntity<Map<String, String>> dbUnavailable() {
        return ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE).body(Map.of("error", "database unavailable"));
    }
}
