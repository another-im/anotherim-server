-- The message archive (mod_mam's table archive) partitioned by month on
-- PostgreSQL: applied to the database before ejabberd first starts (the
-- bundled postgres' init, `make pg-schema` for one of your own), then
-- `make pg-partitions` keeps the months ahead. Idempotent: run again, it
-- changes nothing but the function and the months ahead.
--
-- archive's columns and five indexes are upstream's (mod_mam_sql's
-- schema 2, multihost: server_host); timestamp is µs since the epoch (the
-- stanza id) and the partition key. Upstream has no primary key or unique
-- index on archive, so ejabberd needs no change: an insert lands in its
-- month's partition, a MAM query (always by server_host and username,
-- ordered by timestamp) reads the months newest first and stops at its
-- LIMIT, a time bound prunes the months outside it. archive_default
-- takes a row no month is made for yet: an insert never fails.
--
-- ejabberd's update_sql_schema reads a table's columns and indexes for
-- plain tables only (relkind 'r'), so on a partitioned archive it could
-- not guess mod_mam's schema version and would never create
-- archive_prefs: both, and the version, are written here, as ejabberd
-- writes them. A plain archive already there (ejabberd started first) is
-- left alone with a notice: migrate/archive-migrate-1.sql and -2.sql
-- turn it into this.

CREATE TABLE IF NOT EXISTS schema_version (
    module text NOT NULL,
    version bigint NOT NULL,
    PRIMARY KEY (module)
);

CREATE TABLE IF NOT EXISTS archive_prefs (
    username text NOT NULL,
    server_host text NOT NULL,
    def text NOT NULL,
    always text NOT NULL,
    never text NOT NULL,
    created_at TIMESTAMP NOT NULL DEFAULT now(),
    PRIMARY KEY (server_host, username)
);

DO $$
BEGIN
    IF to_regclass('archive') IS NULL THEN
        CREATE TABLE archive (
            username text NOT NULL,
            server_host text NOT NULL,
            timestamp BIGINT NOT NULL,
            peer text NOT NULL,
            bare_peer text NOT NULL,
            xml text NOT NULL,
            txt text,
            id BIGSERIAL,
            kind text,
            nick text,
            origin_id text,
            created_at TIMESTAMP NOT NULL DEFAULT now()
        ) PARTITION BY RANGE (timestamp);
        -- the names update_sql_schema gives them
        CREATE INDEX i_archive_server_host_username_timestamp ON archive USING btree (server_host, username, timestamp);
        CREATE INDEX i_archive_server_host_username_peer ON archive USING btree (server_host, username, peer);
        CREATE INDEX i_archive_server_host_username_bare_peer ON archive USING btree (server_host, username, bare_peer);
        CREATE INDEX i_archive_server_host_timestamp ON archive USING btree (server_host, timestamp);
        CREATE INDEX i_archive_server_host_username_origin_id ON archive USING btree (server_host, username, origin_id);
    ELSIF (SELECT relkind FROM pg_class WHERE oid = 'archive'::regclass) <> 'p' THEN
        RAISE NOTICE 'archive is a plain table (ejabberd made it): left alone; migrate/archive-migrate-1.sql and -2.sql partition it';
        RETURN;
    END IF;
    IF to_regclass('archive_default') IS NULL THEN
        CREATE TABLE archive_default PARTITION OF archive DEFAULT;
    END IF;
END $$;

INSERT INTO schema_version (module, version) VALUES ('mod_mam_sql', 2)
    ON CONFLICT (module) DO NOTHING;

-- anotherim_archive_partitions(N): a partition archive_yYYYYmMM for this
-- month (UTC) and each of the N after it that has none, every month's
-- [start, next start) in µs; returns how many it made. A month that
-- overlaps a partition there (the history one a migration attached) is
-- skipped. Rows in archive_default for a month it makes move into it, in
-- the same transaction. Several nodes may call it at once: one at a time
-- (an advisory lock), the others then find the months made. Each
-- partition is made apart and attached (attaching locks archive less
-- than CREATE ... PARTITION OF does: its readers and writers go on); a
-- lock it waits 5 s for fails the call, nothing half done.
CREATE OR REPLACE FUNCTION anotherim_archive_partitions(months_ahead int DEFAULT 24)
RETURNS int LANGUAGE plpgsql AS $$
DECLARE
    month0 timestamp := date_trunc('month', now() AT TIME ZONE 'UTC');
    lo timestamp;
    lo_us bigint;
    hi_us bigint;
    part text;
    cols text;
    made int := 0;
BEGIN
    IF to_regclass('archive') IS NULL
       OR (SELECT relkind FROM pg_class WHERE oid = 'archive'::regclass) <> 'p' THEN
        RAISE NOTICE 'archive is not partitioned: no partitions made';
        RETURN 0;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('anotherim_archive_partitions'));
    PERFORM set_config('lock_timeout', '5s', true);
    SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) INTO cols
        FROM pg_attribute WHERE attrelid = 'archive'::regclass AND attnum > 0 AND NOT attisdropped;
    FOR m IN 0..months_ahead LOOP
        lo := month0 + make_interval(months => m);
        part := 'archive_' || to_char(lo, '"y"YYYY"m"MM');
        CONTINUE WHEN to_regclass(part) IS NOT NULL;
        lo_us := extract(epoch FROM lo AT TIME ZONE 'UTC')::bigint * 1000000;
        hi_us := extract(epoch FROM (lo + interval '1 month') AT TIME ZONE 'UTC')::bigint * 1000000;
        BEGIN
            EXECUTE format('CREATE TABLE %I (LIKE archive INCLUDING DEFAULTS)', part);
            IF to_regclass('archive_default') IS NOT NULL THEN
                -- no row comes in for the month until it is attached
                LOCK TABLE archive_default IN EXCLUSIVE MODE;
                PERFORM 1 FROM archive_default WHERE timestamp >= lo_us AND timestamp < hi_us LIMIT 1;
                IF FOUND THEN
                    EXECUTE format('INSERT INTO %I (%s) SELECT %s FROM archive_default WHERE timestamp >= %s AND timestamp < %s',
                                   part, cols, cols, lo_us, hi_us);
                    DELETE FROM archive_default WHERE timestamp >= lo_us AND timestamp < hi_us;
                END IF;
            END IF;
            EXECUTE format('ALTER TABLE archive ATTACH PARTITION %I FOR VALUES FROM (%s) TO (%s)', part, lo_us, hi_us);
            made := made + 1;
        EXCEPTION WHEN invalid_object_definition THEN
            -- overlaps a partition there: the history one (its CREATE undone with it)
            NULL;
        END;
    END LOOP;
    RETURN made;
END $$;

SELECT anotherim_archive_partitions(24);
