# A large archive

## Archive migration

For ejabberd. A server whose `archive` is one plain table (one from
ProcessOne's packages, for instance) partitions it in place with the files in `ejabberd/sql/migrate/`.
Nothing is copied: the old table becomes the history partition
`archive_old` (every row before the cut), new rows go into monthly
partitions from the cut on. The files take whatever columns the table has
(origin_id or not) and find its indexes by their columns, whatever they
are named.

1. Backup (`pg_dump`, or a fresh base backup). Check `\d archive` and
   `SELECT * FROM schema_version WHERE module = 'mod_mam_sql'` (2).
2. Online, ejabberd running:
   `psql -v ON_ERROR_STOP=1 -h <host> -U ejabberd -d ejabberd -f ejabberd/sql/migrate/archive-migrate-1.sql`.
   It builds any missing upstream index CONCURRENTLY and validates
   `CHECK (timestamp < cut)` (a scan that blocks no reader or writer). It
   prints the deadline: step 3 must run before it — from the cut on the
   CHECK refuses new rows (`ALTER TABLE archive DROP CONSTRAINT
   archive_old_range` undoes step 2). The cut is the next month's start,
   or the one after when that is under 7 days away.
3. The swap, ejabberd may keep running:
   `psql -v ON_ERROR_STOP=1 ... -f ejabberd/sql/migrate/archive-migrate-2.sql`.
   One transaction: rename, a partitioned `archive` with the same columns,
   its indexes, the id sequence, `archive_old` attached as
   `[MINVALUE, cut)` (no scan: the CHECK), `archive_default`; then the
   monthly partitions 24 months ahead (`archive-partitioned.sql`). Its
   lock waits at most 5 s for a running query (then it fails, nothing
   done: run it again).
4. Verify: `\d+ archive` (partitioned, `archive_old` and the months), a
   MAM page in a client, `ejabberdctl account_quota_usage <user> <host>`.
   ejabberd's update_sql_schema finds `schema_version` at 2 and leaves the
   table alone.
5. Once a year or so (`make pg-schema` again on the image):
   `psql ... -c 'SELECT anotherim_archive_partitions(24)'`.

Rollback: `ejabberd/sql/migrate/archive-rollback.sql` (one transaction:
detach `archive_old`, copy back the rows written since, drop the
partitioned table, names and sequence as before).

Measured (`make test-archive-partition`, ROWS=2000000: 2.4 GB with
indexes, postgres:17 capped at 2 CPUs / 2 GB on a shared host, pgbench
inserting 100 rows/s with prepared statements as ejabberd does): step 1
15 s (the CHECK's scan and one index built), step 2 0.2 s with the 24
monthly partitions, the 25 inserts begun during it waited at most 14 ms,
none failed, all landed; rollback 0.26 s. For 4.7 GB expect about a
minute for step 1 (an estimate) and the same fraction of a second for step 2:
the swap touches no row. **Recommended: ejabberd running** (no restart window);
a quiet hour keeps a long MAM query from holding the swap's lock past
its 5 s.

Queries on the partitioned table (EXPLAIN ANALYZE, warm session, same
dataset): a MAM last page is a Merge Append of every partition's
`(server_host, username, timestamp)` index read backward, stopped at the
LIMIT — 0.16 ms execution, planning 0.9 ms with 26 partitions and 3.7 ms
with 62 (about 0.05 ms per partition a query does not prune; mod_mam's
queries are not prepared, so each is planned). The same page on the plain
table (1M-row run): 0.06 ms planning, 0.05 ms execution; a user's
COUNT(*) 3.5 ms plain, 5.8 ms with 26 partitions, 15 ms with 62. An ordered Append (no
merge) is not possible with a DEFAULT partition; the cost is one index
probe per partition. A page with a time bound prunes to its months
(0.13 ms planning). Without a time bound, every partition is planned and
probed: mod_mam's COUNT(*) per query, is_empty, the origin_id lookup of a
retraction, remove_user, and mod_account_quota's sums. mod_account_quota
reads `octet_length(xml)` from the heap (no covering index), so its sums
cost the same rows read as on the plain table (3 s cold for a 115 000-row
account here). Upstream master's (the image's, not
26.09's) id check `SELECT COUNT(*) FROM archive WHERE timestamp IN (...)`
has no server_host: a full scan of the `(server_host, timestamp)` index
(78 ms here, growing with the table), on a plain table the same.
PostgreSQL settings: the defaults (`enable_partition_pruning` on);
`enable_partitionwise_aggregate` buys nothing (no query groups by the
partition key). Keep the months ahead at 24, not more; history beyond a
few years is better dropped by month than kept as hundreds of partitions.

## Sleeping phones

On ejabberd the session of an app of ours is held for up to a day while the
phone sleeps, and what comes meanwhile without a loud push waits in memory: 20
to 28 MB for 1,000 OMEMO messages of a room with 30 devices, 3 MB for 1,000
Megolm messages (measured without a server around it). At 1,200 waiting stanzas
or 32 MB the session gets five minutes more and ends, so reckon with some 32 MB
at most for each sleeping phone in a busy OMEMO room. If that is too much, lower
`resume_timeout` of `mod_push_keepalive` in `ejabberd.yml`.
