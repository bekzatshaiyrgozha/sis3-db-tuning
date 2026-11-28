package kz.kbtu.highload.images;

import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.Base64;

/**
 * Opaque page cursor. The API contract (SIS #1: ?cursor=...&limit=20 -> {items, next_cursor})
 * is the same for both strategies, only the content differs:
 *   offset: "o:<offset>"
 *   keyset: "k:<created_at ISO-8601>|<id>"  -> WHERE (created_at, id) < (?, ?)
 */
public sealed interface Cursor {

    record Offset(int offset) implements Cursor {}

    record Keyset(Instant createdAt, String id) implements Cursor {}

    static Cursor decode(String raw) {
        if (raw == null || raw.isBlank()) {
            return null;
        }
        String s;
        try {
            s = new String(Base64.getUrlDecoder().decode(raw), StandardCharsets.UTF_8);
        } catch (IllegalArgumentException e) {
            throw new BadCursorException();
        }
        try {
            if (s.startsWith("o:")) {
                return new Offset(Integer.parseInt(s.substring(2)));
            }
            if (s.startsWith("k:")) {
                int bar = s.indexOf('|');
                return new Keyset(Instant.parse(s.substring(2, bar)), s.substring(bar + 1));
            }
        } catch (RuntimeException e) {
            throw new BadCursorException();
        }
        throw new BadCursorException();
    }

    static String encode(Cursor c) {
        String s = switch (c) {
            case Offset o -> "o:" + o.offset();
            case Keyset k -> "k:" + k.createdAt() + "|" + k.id();
        };
        return Base64.getUrlEncoder().withoutPadding().encodeToString(s.getBytes(StandardCharsets.UTF_8));
    }

    class BadCursorException extends RuntimeException {
        public BadCursorException() {
            super("invalid cursor");
        }
    }
}
