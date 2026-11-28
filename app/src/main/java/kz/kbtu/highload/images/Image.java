package kz.kbtu.highload.images;

import java.time.Instant;

public record Image(
        String id,
        long ownerId,
        String url,
        String contentType,
        int sizeBytes,
        int width,
        int height,
        Instant createdAt) {
}
