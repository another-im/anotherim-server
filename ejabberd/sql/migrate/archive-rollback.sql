-- Undoing archive-migrate-2.sql: archive a plain table again, with every
-- row (those the monthly partitions and archive_default took since copied
-- into it), its indexes' names and the id sequence back. One transaction;
-- its lock lasts the copy of the rows written since the migration.
-- psql -v ON_ERROR_STOP=1 -f archive-rollback.sql
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout = '5s';
LOCK TABLE archive IN ACCESS EXCLUSIVE MODE;
DO $$
DECLARE
    seq text;
    cols text;
    r record;
BEGIN
    IF (SELECT relkind FROM pg_class WHERE oid = 'archive'::regclass) <> 'p'
       OR NOT EXISTS (SELECT 1 FROM pg_inherits WHERE inhparent = 'archive'::regclass
                      AND inhrelid = to_regclass('archive_old')) THEN
        RAISE NOTICE 'archive has no partition archive_old: nothing to undo';
        RETURN;
    END IF;
    seq := pg_get_serial_sequence('archive', 'id');
    ALTER TABLE archive DETACH PARTITION archive_old;
    ALTER TABLE archive_old DROP CONSTRAINT IF EXISTS archive_old_range;
    SELECT string_agg(quote_ident(attname), ', ' ORDER BY attnum) INTO cols
        FROM pg_attribute WHERE attrelid = 'archive_old'::regclass AND attnum > 0 AND NOT attisdropped;
    EXECUTE format('INSERT INTO archive_old (%s) SELECT %s FROM archive', cols, cols);
    IF seq IS NOT NULL THEN
        -- before the DROP, which would take an owned sequence with it
        EXECUTE format('ALTER SEQUENCE %s OWNED BY archive_old.id', seq);
    END IF;
    DROP TABLE archive;
    ALTER TABLE archive_old RENAME TO archive;
    FOR r IN SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
             WHERE i.indrelid = 'archive'::regclass AND c.relname LIKE 'archive\_old\_%' LOOP
        EXECUTE format('ALTER INDEX %I RENAME TO %I', r.relname, substr(r.relname, 13));
    END LOOP;
    RAISE NOTICE 'archive is a plain table again';
END $$;
COMMIT;
