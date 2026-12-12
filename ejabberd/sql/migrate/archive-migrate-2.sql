-- Partitioning a plain archive, step 2 of 2 (after archive-migrate-1.sql,
-- before the cut it printed): one transaction, no row copied, under a
-- second with ejabberd running (its inserts wait for it, then go on into
-- the partitioned table). psql -v ON_ERROR_STOP=1 -f archive-migrate-2.sql
--
-- archive becomes archive_old; a partitioned archive with the same
-- columns (LIKE, whatever ejabberd version made them), the upstream
-- indexes and the id sequence takes its name; archive_old is attached as
-- the history partition [MINVALUE, cut), its indexes as the parent's
-- (step 1 made them all: none is built here, and the CHECK of step 1
-- spares the scan); then archive_default and, by archive-partitioned.sql,
-- the monthly partitions from cut on. archive-rollback.sql undoes it.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
LOCK TABLE archive IN ACCESS EXCLUSIVE MODE;
DO $$
DECLARE
    cut bigint;
    seq text;
    r record;
    std text[] := ARRAY['server_host,username,timestamp', 'server_host,username,peer',
                        'server_host,username,bare_peer', 'server_host,timestamp',
                        'server_host,username,origin_id'];
    s text;
    cols text[];
BEGIN
    IF (SELECT relkind FROM pg_class WHERE oid = 'archive'::regclass) <> 'r' THEN
        RAISE NOTICE 'archive is partitioned already: nothing to do';
        RETURN;
    END IF;
    SELECT substring(pg_get_constraintdef(oid) FROM '(\d+)')::bigint INTO cut
        FROM pg_constraint WHERE conrelid = 'archive'::regclass AND conname = 'archive_old_range' AND convalidated;
    IF cut IS NULL THEN
        RAISE EXCEPTION 'archive has no validated archive_old_range: run archive-migrate-1.sql first';
    END IF;
    seq := pg_get_serial_sequence('archive', 'id');
    ALTER TABLE archive RENAME TO archive_old;
    -- its indexes under the names the parent's take
    FOR r IN SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
             WHERE i.indrelid = 'archive_old'::regclass
               AND c.relname IN (SELECT 'i_archive_' || replace(x, ',', '_') FROM unnest(std) x) LOOP
        EXECUTE format('ALTER INDEX %I RENAME TO %I', r.relname, 'archive_old_' || r.relname);
    END LOOP;
    CREATE TABLE archive (LIKE archive_old INCLUDING DEFAULTS) PARTITION BY RANGE (timestamp);
    FOREACH s IN ARRAY std LOOP
        cols := string_to_array(s, ',');
        CONTINUE WHEN (SELECT count(*) FROM pg_attribute WHERE attrelid = 'archive'::regclass
                       AND NOT attisdropped AND attname = ANY (cols)) < cardinality(cols);
        EXECUTE format('CREATE INDEX %I ON archive USING btree (%s)', 'i_archive_' || replace(s, ',', '_'),
                       (SELECT string_agg(quote_ident(c), ', ') FROM unnest(cols) c));
    END LOOP;
    IF seq IS NOT NULL THEN
        EXECUTE format('ALTER SEQUENCE %s OWNED BY archive.id', seq);
    END IF;
    EXECUTE format('ALTER TABLE archive ATTACH PARTITION archive_old FOR VALUES FROM (MINVALUE) TO (%s)', cut);
    CREATE TABLE archive_default PARTITION OF archive DEFAULT;
    RAISE NOTICE 'archive partitioned: archive_old holds every row before %', cut;
END $$;
COMMIT;
\ir ../archive-partitioned.sql
