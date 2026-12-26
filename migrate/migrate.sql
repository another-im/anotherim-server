-- Copyright (c) 2026 Another Foundation MTÜ
-- SPDX-License-Identifier: MPL-2.0
--
-- The migration's own schema in the target's database (docs/migrate.md): what
-- its steps leave each other and the SQL that needs the catalogs. migrate.sh
-- applies it at every step (idempotent) and drops the schema at the end.
SET client_min_messages = warning;
CREATE SCHEMA IF NOT EXISTS migrate;
SET search_path = migrate, public;

-- the sources, numbered from 1 (their rows' numbers: below)
CREATE TABLE IF NOT EXISTS source (name text PRIMARY KEY, no serial, staged text NOT NULL DEFAULT '');
-- the operator's list (IMPORT_LIST), a row a line
CREATE TABLE IF NOT EXISTS list (n int, action text, jid text, source text, rest text);
-- what each source has under an address of its own: an account (shut: nobody
-- can sign in to it), a room, the name of a deleted account (closed), or a
-- domain or service with something of its own (its shared groups, nodes, nicks).
-- odd: a name no address has, so nobody can reach it
CREATE TABLE IF NOT EXISTS has (source text, jid text, kind text, shut boolean NOT NULL DEFAULT false, last bigint, bytes bigint,
    odd boolean NOT NULL DEFAULT false, PRIMARY KEY (source, jid, kind));
-- and which source each address comes from: one, and it alone gives rows of it
CREATE TABLE IF NOT EXISTS given (jid text PRIMARY KEY, source text NOT NULL);
-- every address the sources serve: accounts, rooms, uploads, pubsub, component
CREATE TABLE IF NOT EXISTS address (source text, address text, kind text, PRIMARY KEY (source, address, kind));
-- where this deployment has rooms, and of which of its domains (migrate.sh, room_words)
CREATE TABLE IF NOT EXISTS room_host (address text PRIMARY KEY, domain text NOT NULL);
-- room_domain(SOURCE, ADDRESS): the domain of SOURCE's own whose rooms are at ADDRESS here; nothing when they cannot be
CREATE OR REPLACE FUNCTION room_domain(src text, host text) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT r.domain FROM migrate.room_host r JOIN migrate.address d ON d.source = src AND d.kind = 'accounts' AND d.address = r.domain WHERE r.address = host
$$;
-- left-out accounts whose name the import closed with a tombstone
CREATE TABLE IF NOT EXISTS closed (username text, host text, PRIMARY KEY (host, username));
-- Rows of this server's own making are numbered from 10,000,000,000 on, those
-- of source N from N * 100,000,000: they never meet.
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT format('%I.%I', sn.nspname, s.relname) AS seq
             FROM pg_class s JOIN pg_namespace sn ON sn.oid = s.relnamespace
             JOIN pg_sequence q ON q.seqrelid = s.oid
             WHERE s.relkind = 'S' AND sn.nspname = 'public' AND q.seqmax > 10000000000
    LOOP
        EXECUTE format('SELECT setval(%L, greatest(10000000000, (SELECT last_value FROM %s)))', r.seq, r.seq);
    END LOOP;
END $$;

-- ---- ejabberd's tables
-- who: the address a row belongs to, {SH} the row's domain (the table is t); slice: the target's rows that came from the
-- source, {D} its domains, {LO} and {HI} its numbers; off: the numbered
-- columns
CREATE TABLE IF NOT EXISTS tables (ord serial, name text PRIMARY KEY, who text, slice text, off text[]);
TRUNCATE tables RESTART IDENTITY;
INSERT INTO tables (name, who, slice, off)
SELECT name, 't.username || ''@'' || {SH}', 't.server_host = ANY ({D})', '{}'
FROM unnest(ARRAY['users', 'last', 'rosterusers', 'rostergroups', 'roster_version', 'spool', 'archive_prefs', 'vcard', 'private_storage',
    'privacy_default_list', 'motd', 'push_session', 'apush_sibling', 'client_access']) WITH ORDINALITY AS u(name, o)
ORDER BY o;
INSERT INTO tables (name, who, slice, off) VALUES
('vcard_search', 't.lusername || ''@'' || {SH}', 't.server_host = ANY ({D})', '{}'),
-- (a name closed by this migration is not the source's)
('tombstones', 't.username || ''@'' || {SH}', 't.server_host = ANY ({D}) AND NOT EXISTS (SELECT 1 FROM migrate.closed c WHERE c.host = t.server_host AND c.username = t.username)', '{}'),
('account_limit', 't.username || ''@'' || {SH}', 't.server_host = ANY ({D})', '{}'),
('sr_group', '{SH}', 't.server_host = ANY ({D})', '{}'),
('sr_user', '{SH}', 't.server_host = ANY ({D})', '{}'),
('privacy_list', 't.username || ''@'' || {SH}', 't.server_host = ANY ({D})', '{id}'),
('privacy_list_data', '(SELECT p.username || ''@'' || {SH} FROM privacy_list p WHERE p.id = t.id)', 't.id BETWEEN {LO} AND {HI}', '{id}'),
('muc_room', 't.name || ''@'' || t.host', 't.server_host = ANY ({D})', '{}'),
('muc_room_subscribers', 't.room || ''@'' || t.host', 't.host IN (SELECT host FROM public.muc_room WHERE server_host = ANY ({D}))', '{}'),
('muc_registered', 't.host', 't.server_host = ANY ({D})', '{}'),
('pubsub_node', 'split_part(t.host, ''/'', 1)', 't.nodeid BETWEEN {LO} AND {HI}', '{nodeid}'),
('archive', 'CASE WHEN t.username LIKE ''%@%'' THEN t.username ELSE t.username || ''@'' || {SH} END', 't.server_host = ANY ({D})', '{}');
INSERT INTO tables (name, who, slice, off)
SELECT name, '(SELECT split_part(n.host, ''/'', 1) FROM pubsub_node n WHERE n.nodeid = t.nodeid)',
    't.nodeid BETWEEN {LO} AND {HI}', CASE name WHEN 'pubsub_state' THEN '{nodeid,stateid}' ELSE '{nodeid}' END::text[]
FROM unnest(ARRAY['pubsub_node_option', 'pubsub_node_owner', 'pubsub_state', 'pubsub_item']) AS u(name);

-- what is not copied, and why
CREATE TABLE IF NOT EXISTS skipped (name text PRIMARY KEY, why text);
TRUNCATE skipped;
INSERT INTO skipped VALUES
('sm', 'sessions: they end with the server'), ('route', 'sessions'), ('bosh', 'sessions'), ('proxy65', 'transfers under way'),
('muc_online_room', 'the online rooms, made anew'), ('muc_online_users', 'the online rooms, made anew'),
('caps_features', 'a cache, made anew'), ('schema_version', 'the target has its own'),
('upload_owner', 'whose files a gateway sent: the gateways do not come along'),
('auth_fast_tokens', 'sign-in tokens: people sign in once by password'), ('invite_token', 'invitations: issue new ones'),
('oauth_token', 'API tokens: issue new ones'), ('oauth_client', 'API tokens: issue new ones');

-- plan(COLS, DOMAINS, SOURCE): for each table the source has, what to run.
-- COLS: {table: [columns]}. Of a source come the rows of the addresses it
-- gives; the staging database has a table `given` with them.
CREATE OR REPLACE FUNCTION plan(cols jsonb, domains text[], src_name text)
RETURNS TABLE (ord int, name text, problem text, all_sql text, copy_sql text, dst_cols text, slice text, src_print text, dst_print text)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE
    t record; c record;
    has text[]; sh text; src text[]; dst text[]; hash_src text; hash_dst text; cond text; own text; who text;
    lo bigint := (SELECT x.no FROM migrate.source x WHERE x.name = src_name) * 100000000::bigint;
BEGIN
    FOR t IN SELECT * FROM migrate.tables x WHERE plan.cols ? x.name ORDER BY x.ord LOOP
        ord := t.ord; name := t.name; problem := NULL; src := '{}'; dst := '{}';
        has := ARRAY(SELECT jsonb_array_elements_text(plan.cols -> t.name));
        IF to_regclass('public.' || quote_ident(t.name)) IS NULL THEN
            problem := 'the target has no such table';
        END IF;
        sh := CASE WHEN 'server_host' = ANY (has) THEN 't.server_host' ELSE quote_literal(plan.domains[1]) END;
        -- (a privacy list's items carry no domain, the list does)
        IF t.name = 'privacy_list_data' AND plan.cols -> 'privacy_list' ? 'server_host' THEN sh := 'p.server_host'; END IF;
        FOR c IN SELECT a.attname::text AS n, a.attnotnull AND NOT a.atthasdef AS needed FROM pg_attribute a
                 WHERE a.attrelid = to_regclass('public.' || quote_ident(t.name)) AND a.attnum > 0 AND NOT a.attisdropped ORDER BY a.attnum LOOP
            IF c.n = ANY (has) THEN
                src := src || CASE WHEN c.n = ANY (t.off) THEN format('(t.%I + %s)', c.n, lo) ELSE format('t.%I', c.n) END;
            ELSIF c.n = 'server_host' THEN
                src := src || sh;
            ELSE
                IF c.needed THEN problem := format('the source has no column %s', c.n); END IF;
                CONTINUE;
            END IF;
            dst := dst || quote_ident(c.n);
        END LOOP;
        IF problem IS NULL AND EXISTS (SELECT 1 FROM unnest(has) h WHERE NOT quote_ident(h) = ANY (dst)) THEN
            problem := 'the target has no column ' || (SELECT string_agg(h, ', ') FROM unnest(has) h WHERE NOT quote_ident(h) = ANY (dst));
        END IF;
        own := CASE WHEN 'server_host' = ANY (has) THEN format('t.server_host = ANY (%L::text[])', plan.domains) ELSE 'true' END;
        all_sql := format('SELECT count(*) FROM %I t WHERE %s', t.name, own);
        who := replace(t.who, '{SH}', sh);
        cond := format('%s AND %s IN (SELECT jid FROM public.given)', own, who);
        copy_sql := format('SELECT %s FROM %I t WHERE %s', array_to_string(src, ', '), t.name, cond);
        dst_cols := array_to_string(dst, ', ');
        slice := replace(replace(replace(t.slice, '{D}', quote_literal(plan.domains) || '::text[]'), '{LO}', lo::text), '{HI}', (lo + 99999999)::text)
            || format(' AND %s IN (SELECT jid FROM migrate.given WHERE source = %L)', replace(t.who, '{SH}', CASE t.name WHEN 'privacy_list_data' THEN 'p.server_host' ELSE 't.server_host' END), src_name);
        hash_src := (SELECT 'hashtextextended(ROW(' || string_agg(s || '::text', ', ' ORDER BY o) || ')::text, 0)' FROM unnest(src) WITH ORDINALITY u(s, o));
        hash_dst := (SELECT 'hashtextextended(ROW(' || string_agg('t.' || d || '::text', ', ' ORDER BY o) || ')::text, 0)' FROM unnest(dst) WITH ORDINALITY u(d, o));
        IF t.name = 'archive' THEN
            -- a line a day: the day, its rows, their sum
            src_print := format('SELECT t.timestamp / 86400000000, count(*), sum(%s::numeric) FROM archive t WHERE %s GROUP BY 1 ORDER BY 1', hash_src, cond);
            dst_print := format('SELECT t.timestamp / 86400000000, count(*), sum(%s::numeric) FROM archive t WHERE %s GROUP BY 1 ORDER BY 1', hash_dst, slice);
        ELSE
            src_print := format('SELECT count(*), coalesce(sum(%s::numeric), 0) FROM %I t WHERE %s', hash_src, t.name, cond);
            dst_print := format('SELECT count(*), coalesce(sum(%s::numeric), 0) FROM %I t WHERE %s', hash_dst, t.name, slice);
        END IF;
        RETURN NEXT;
    END LOOP;
END $$;

-- ---- the archives of a dump
-- an owner (account or room) of a dump as it is to be here; the files its archive is in
CREATE TABLE IF NOT EXISTS owner (source text, host text, owner text, room boolean, username text, server_host text, taken boolean NOT NULL,
    n bigint, sum numeric, PRIMARY KEY (source, host, owner));
CREATE UNLOGGED TABLE IF NOT EXISTS part (host text, owner text, path text);
CREATE UNLOGGED TABLE IF NOT EXISTS ids (host text, owner text, id text, ts bigint);          -- an old archive id's new one
CREATE UNLOGGED TABLE IF NOT EXISTS refs (host text, owner text, ts bigint, id text);         -- a message naming an old id
CREATE UNLOGGED TABLE IF NOT EXISTS bad (host text, owner text, ts bigint, why text);         -- a message that could not be taken

-- prepare(SOURCE): from the temporary tables m (the manifest) and o (the lines
-- of owners.jsonl).
CREATE OR REPLACE FUNCTION prepare(src text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
    CREATE TEMP TABLE w ON COMMIT DROP AS
        SELECT x.*, CASE WHEN x.room THEN x.owner || '@' || x.host ELSE x.owner END AS username,
            CASE WHEN x.room THEN migrate.room_domain(src, x.host) ELSE x.host END AS server_host,
            EXISTS (SELECT 1 FROM migrate.given g WHERE g.jid = x.owner || '@' || x.host AND g.source = src) AS taken
        FROM o, json_to_record(o.line::json) AS x(host text, owner text, room boolean, n bigint, sum numeric, parts json);
    -- (what the dump says is a stranger's word: nothing of a domain it does not name, no file but its own)
    SELECT w.host INTO r FROM w WHERE w.host NOT IN (SELECT json_object_keys(m.line::json -> 'hosts') FROM m) LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'the dump has something of %, which is not among its domains', r.host; END IF;
    -- (and of its kind there: a domain it calls a gateway's has no accounts; the check for clashes goes by the kinds)
    SELECT w.host INTO r FROM w WHERE NOT EXISTS (SELECT 1 FROM m, json_each_text(m.line::json -> 'hosts') h WHERE h.key = w.host AND h.value = CASE WHEN w.room THEN 'rooms' ELSE 'accounts' END) LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'the dump has accounts or rooms of %, which it says is something else', r.host; END IF;
    -- (a name goes into lists that have a line an account; none a server takes has such a character)
    SELECT w.host INTO r FROM w WHERE w.owner ~ '[[:cntrl:]]' OR w.host ~ '[[:cntrl:]]' LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'the dump has a name with control characters in it: no server takes one'; END IF;
    SELECT p.path INTO r FROM w, json_array_elements_text(w.parts) p(path) WHERE p.path !~ '^[A-Za-z0-9._=-]+/[A-Za-z0-9._=-]+$' OR p.path !~ '\.mam\.' LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'an archive of the dump is not where a dump has it: %', r.path; END IF;
    SELECT w.host INTO r FROM w WHERE w.taken AND w.server_host IS NULL LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'the rooms of % have no place here', r.host; END IF;
    INSERT INTO migrate.part SELECT w.host, w.owner, p.path FROM w, json_array_elements_text(w.parts) p(path) WHERE w.taken;
    INSERT INTO migrate.owner SELECT src, host, owner, room, username, server_host, taken, n, sum FROM w;
END $$;

-- take(): the rows in the temporary table r (migrate_xep0227.erl)
CREATE OR REPLACE FUNCTION take() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id)
        SELECT o.username, o.server_host, r.ts, r.peer, r.bare, r.xml, r.body, CASE WHEN o.room THEN 'groupchat' ELSE 'chat' END, r.nick, r.origin
        FROM r JOIN migrate.owner o USING (host, owner) WHERE o.taken AND r.bad IS NULL ORDER BY r.ts;
    INSERT INTO migrate.bad SELECT host, owner, ts, bad FROM r WHERE bad IS NOT NULL;
    INSERT INTO migrate.ids SELECT host, owner, id, ts FROM r WHERE bad IS NULL AND id <> '';
    INSERT INTO migrate.refs SELECT host, owner, ts, f FROM r, string_to_table(r.refs, E'\x1e') f WHERE r.refs <> '';
END $$;

-- resolve(): a message that names another by its old id names it by the new
-- one, the id being written as the rows' XML writes it (fast_xml). What was
-- not found in the message stays in refs, and the report counts it.
CREATE OR REPLACE FUNCTION in_xml(v text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT 'id=''' || replace(replace(replace(replace(replace(v, '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&apos;') || ''''
$$;
CREATE OR REPLACE FUNCTION resolve() RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE r record; done bigint := 0; found_rows bigint;
BEGIN
    FOR r IN SELECT f.ctid AS row, o.username, o.server_host, f.ts, f.id, i.ts AS new
             FROM migrate.refs f JOIN migrate.ids i USING (host, owner, id) JOIN migrate.owner o USING (host, owner) WHERE o.taken LOOP
        UPDATE public.archive a SET xml = replace(a.xml, migrate.in_xml(r.id), migrate.in_xml(r.new::text))
            WHERE a.server_host = r.server_host AND a.username = r.username AND a.timestamp = r.ts AND position(migrate.in_xml(r.id) IN a.xml) > 0;
        GET DIAGNOSTICS found_rows = ROW_COUNT;
        CONTINUE WHEN found_rows = 0;
        DELETE FROM migrate.refs WHERE ctid = r.row;
        done := done + 1;
    END LOOP;
    RETURN done;
END $$;

-- compare(SOURCE): the owners whose archive here is not the dump's
CREATE OR REPLACE FUNCTION compare(src text) RETURNS TABLE (host text, owner text, want bigint, got bigint) LANGUAGE sql AS $$
    WITH got AS (
        SELECT a.server_host, a.username, count(*) AS n, sum(a.timestamp % 1000003) AS sum FROM public.archive a
        WHERE a.server_host IN (SELECT o.server_host FROM migrate.owner o WHERE o.source = src) GROUP BY 1, 2),
    want AS (
        SELECT o.host, o.owner, o.username, o.server_host, CASE WHEN o.taken THEN o.n - count(b.ts) ELSE 0 END AS n,
            CASE WHEN o.taken THEN o.sum - coalesce(sum(b.ts % 1000003), 0) ELSE 0 END AS sum
        FROM migrate.owner o LEFT JOIN migrate.bad b USING (host, owner)
        -- (one that another source gives is that one's to compare)
        WHERE o.source = src AND (o.taken OR o.owner || '@' || o.host NOT IN (SELECT jid FROM migrate.given)) GROUP BY 1, 2, 3, 4, o.taken, o.n, o.sum)
    SELECT w.host, w.owner, w.n, coalesce(g.n, 0) FROM want w LEFT JOIN got g USING (server_host, username)
    WHERE (w.n, w.sum) <> (coalesce(g.n, 0), coalesce(g.sum, 0))
$$;

-- clashes(DOMAINS): what stands in the way of these sources being one
-- deployment, a line each. DOMAINS: the deployment's, NULL when not known.
-- (The rooms' addresses: migrate.sh.)
CREATE OR REPLACE FUNCTION clashes(domains text[]) RETURNS SETOF text LANGUAGE sql AS $$
    WITH a AS (SELECT * FROM migrate.address)
    SELECT format('%s is an address for %s in one source and for %s in another: one of them cannot come', address, min(kind), max(kind)) FROM a GROUP BY address HAVING count(DISTINCT kind) > 1
    UNION ALL SELECT format('%s (%s) is no domain of this deployment: DOMAINS=%s', address, source, (SELECT string_agg(x, ',' ORDER BY o, x) FROM (
            SELECT d.x, d.o FROM unnest(domains) WITH ORDINALITY d (x, o) UNION ALL SELECT DISTINCT address, 1000000 FROM a WHERE kind = 'accounts' AND address <> ALL (domains)) m))
        FROM a WHERE kind = 'accounts' AND address <> ALL (domains)
$$;

-- decide(): of the list and of what the sources have, `given`; and what is
-- not decided or not understood, a line each (no address in it: the list has them)
CREATE OR REPLACE FUNCTION decide() RETURNS SETOF text LANGUAGE plpgsql AS $$
BEGIN
    RETURN QUERY SELECT format('IMPORT_LIST, line %s: ', l.n) || CASE
            WHEN l.action = 'rename' THEN 'nobody is renamed: an address comes as it is, or not at all'
            WHEN l.action NOT IN ('keep', 'drop', '?') OR l.jid = '' OR l.rest <> '' THEN '"keep ADDRESS [SOURCE]" or "drop ADDRESS [SOURCE]"'
            WHEN l.source <> '' AND l.source NOT IN (SELECT name FROM migrate.source) THEN 'no source is called that: ' || (SELECT string_agg(name, ' ' ORDER BY no) FROM migrate.source)
            WHEN l.action = 'drop' AND l.jid NOT IN (SELECT jid FROM migrate.has) THEN 'no source has that address'
            WHEN l.source <> '' AND NOT EXISTS (SELECT 1 FROM migrate.has h WHERE (h.jid, h.source) = (l.jid, l.source)) THEN 'that source does not have the address, and another has'
            ELSE 'another line says otherwise' END
        FROM migrate.list l WHERE l.action NOT IN ('keep', 'drop', '?') OR l.jid = '' OR l.rest <> ''
            OR l.source <> '' AND l.source NOT IN (SELECT name FROM migrate.source) OR l.action = 'drop' AND l.jid NOT IN (SELECT jid FROM migrate.has)
            OR l.source <> '' AND l.jid IN (SELECT jid FROM migrate.has) AND NOT EXISTS (SELECT 1 FROM migrate.has h WHERE (h.jid, h.source) = (l.jid, l.source))
            -- (kept from two sources; or dropped, everywhere or from the very one it is kept from)
            OR EXISTS (SELECT 1 FROM migrate.list o WHERE o.jid = l.jid AND o.n < l.n AND (o.action = 'keep' AND l.action = 'keep' AND o.source <> l.source
                OR o.action = 'keep' AND l.action = 'drop' AND l.source IN ('', o.source) OR o.action = 'drop' AND l.action = 'keep' AND o.source IN ('', l.source))) ORDER BY l.n;
    TRUNCATE migrate.given;
    CREATE TEMP TABLE w ON COMMIT DROP AS SELECT h.jid, h.source, h.kind FROM migrate.has h
        WHERE NOT h.odd AND NOT EXISTS (SELECT 1 FROM migrate.list l WHERE l.jid = h.jid AND (l.action = 'drop' AND l.source IN ('', h.source) OR l.action = 'keep' AND l.source NOT IN ('', h.source)));
    INSERT INTO migrate.given SELECT DISTINCT ON (w.jid) w.jid, w.source FROM w JOIN migrate.source s ON s.name = w.source ORDER BY w.jid, w.kind = 'closed', s.no;
    RETURN QUERY SELECT format('%s addresses are in more than one source, and which of them each comes from is not said (IMPORT_LIST=FILE, "keep ADDRESS SOURCE"). What the other has under it stays behind: two are never made one', count(*))
        FROM (SELECT 1 FROM w WHERE w.kind <> 'closed' GROUP BY w.jid HAVING count(DISTINCT w.source) > 1) d HAVING count(*) > 0;
    DROP TABLE w;
END $$;
