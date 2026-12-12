-- Partitioning a plain archive (an existing server's, or one ejabberd made
-- before archive-partitioned.sql was applied), step 1 of 2: online, with
-- ejabberd running. psql -v ON_ERROR_STOP=1 -f archive-migrate-1.sql
--
-- * every upstream index of archive is there (CREATE INDEX CONCURRENTLY
--   for one missing, by its columns, whatever the existing ones are
--   named): step 2 attaches them as they are, building none in its lock;
-- * CHECK (timestamp < cut) NOT VALID, then VALIDATE: a scan that blocks
--   no reader or writer. cut is the start (UTC) of the next month, or of
--   the one after when the next is less than 7 days away. Step 2 attaches
--   the table as the partition [MINVALUE, cut) and this constraint spares
--   it the scan. Run step 2 BEFORE cut: from cut on, the constraint
--   refuses every new row (ALTER TABLE archive DROP CONSTRAINT
--   archive_old_range undoes this step).
-- Run again, it does what is left.
\set ON_ERROR_STOP on
SET lock_timeout = '5s';

SELECT coalesce((SELECT relkind = 'r' FROM pg_class WHERE oid = to_regclass('archive')), false) AS plain \gset
\if :plain
\else
\echo 'archive is not a plain table (absent, or partitioned already): nothing to do'
\quit
\endif

-- the missing indexes (a broken one a failed run left under the name dropped first)
SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
                         WHERE i.indrelid = 'archive'::regclass AND c.relname = name AND NOT i.indisvalid)
            THEN format('DROP INDEX CONCURRENTLY %I', name) END,
       format('CREATE INDEX CONCURRENTLY %I ON archive USING btree (%s)', name,
              (SELECT string_agg(quote_ident(c), ', ') FROM unnest(cols) c))
FROM (SELECT cols, 'i_archive_' || array_to_string(cols, '_') AS name
      FROM (VALUES (ARRAY['server_host', 'username', 'timestamp']),
                   (ARRAY['server_host', 'username', 'peer']),
                   (ARRAY['server_host', 'username', 'bare_peer']),
                   (ARRAY['server_host', 'timestamp']),
                   (ARRAY['server_host', 'username', 'origin_id'])) AS s(cols)) AS want
WHERE (SELECT count(*) FROM pg_attribute WHERE attrelid = 'archive'::regclass AND NOT attisdropped
       AND attname = ANY (cols)) = cardinality(cols)    -- origin_id may be absent (ejabberd <= 23.10)
  AND NOT EXISTS (
      SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid JOIN pg_am am ON am.oid = c.relam
      WHERE i.indrelid = 'archive'::regclass AND i.indisvalid AND am.amname = 'btree'
        AND i.indpred IS NULL AND i.indexprs IS NULL AND NOT i.indisunique
        AND ARRAY(SELECT a.attname::text FROM unnest(i.indkey::int2[]) WITH ORDINALITY k(n, o)
                  JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.n ORDER BY k.o) = cols)
\gexec

SELECT NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'archive'::regclass
                   AND conname = 'archive_old_range') AS add_check \gset
\if :add_check
SELECT format('ALTER TABLE archive ADD CONSTRAINT archive_old_range CHECK (timestamp < %s) NOT VALID',
              extract(epoch FROM date_trunc('month', (now() AT TIME ZONE 'UTC') + interval '7 days')
                                 + interval '1 month')::bigint * 1000000)
\gexec
\endif
SET lock_timeout = 0;
ALTER TABLE archive VALIDATE CONSTRAINT archive_old_range;

SELECT 'step 1 done: run archive-migrate-2.sql before ' ||
       to_char(to_timestamp(substring(pg_get_constraintdef(oid) FROM '(\d+)')::bigint / 1000000) AT TIME ZONE 'UTC',
               'YYYY-MM-DD HH24:MI "UTC"') AS next
FROM pg_constraint WHERE conrelid = 'archive'::regclass AND conname = 'archive_old_range';
