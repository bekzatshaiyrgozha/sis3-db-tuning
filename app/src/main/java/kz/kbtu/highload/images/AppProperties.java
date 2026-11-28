package kz.kbtu.highload.images;

import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * Feature flags used to switch between the benchmark steps (see README, "Steps").
 *
 * @param schema      plain = single table "images"; partitioned = "images_p" (RANGE by created_at) + "image_uploads"
 * @param pagination  offset = LIMIT/OFFSET; keyset = (created_at, id) cursor
 * @param readReplica true = GET/list go to the streaming replica, writes always go to the primary
 */
@ConfigurationProperties(prefix = "app")
public record AppProperties(String schema, String pagination, boolean readReplica, Db db) {

    public boolean partitioned() {
        return "partitioned".equalsIgnoreCase(schema);
    }

    public boolean keyset() {
        return "keyset".equalsIgnoreCase(pagination);
    }

    public record Db(Pool primary, Pool replica) {}

    public record Pool(String url, String username, String password, int maxPoolSize, int minIdle) {}
}
