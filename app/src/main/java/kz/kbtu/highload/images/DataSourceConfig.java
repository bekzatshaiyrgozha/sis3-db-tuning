package kz.kbtu.highload.images;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import javax.sql.DataSource;

/**
 * Two explicit HikariCP pools: one to the primary (all writes) and one to the read replica.
 * Explicit JdbcTemplates instead of a routing DataSource: it is obvious at every call site
 * where a query goes, which matters for read-your-writes (see ImageService#get).
 */
@Configuration
public class DataSourceConfig {

    @Bean
    @Primary
    public HikariDataSource primaryDataSource(AppProperties props) {
        return pool("primary", props.db().primary(), false);
    }

    @Bean
    public HikariDataSource replicaDataSource(AppProperties props) {
        // When the replica is disabled the pool is never used, keep it tiny and lazy.
        AppProperties.Pool p = props.db().replica();
        return pool("replica", p, true);
    }

    @Bean
    public JdbcTemplate primaryJdbc(@Qualifier("primaryDataSource") DataSource ds) {
        return new JdbcTemplate(ds);
    }

    @Bean
    public JdbcTemplate readJdbc(AppProperties props,
                                 @Qualifier("primaryDataSource") DataSource primary,
                                 @Qualifier("replicaDataSource") DataSource replica) {
        return new JdbcTemplate(props.readReplica() ? replica : primary);
    }

    @Bean
    public PlatformTransactionManager transactionManager(@Qualifier("primaryDataSource") DataSource ds) {
        return new DataSourceTransactionManager(ds);
    }

    @Bean
    public TransactionTemplate writeTx(PlatformTransactionManager tm) {
        return new TransactionTemplate(tm);
    }

    private static HikariDataSource pool(String name, AppProperties.Pool p, boolean readOnly) {
        HikariConfig c = new HikariConfig();
        c.setPoolName(name);
        c.setJdbcUrl(p.url());
        c.setUsername(p.username());
        c.setPassword(p.password());
        c.setMaximumPoolSize(p.maxPoolSize());
        c.setMinimumIdle(p.minIdle());
        c.setReadOnly(readOnly);
        c.setConnectionTimeout(3_000);   // fail fast instead of queueing forever (SIS #1: fail fast)
        c.setInitializationFailTimeout(-1); // do not crash on boot if the replica is still starting
        c.addDataSourceProperty("reWriteBatchedInserts", "true");
        return new HikariDataSource(c);
    }
}
