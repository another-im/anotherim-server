-- Copyright (c) 2026 Another Foundation MTÜ
-- SPDX-License-Identifier: MPL-2.0
--
-- A source ejabberd's staging database (docs/migrate.md): the tables of the
-- newest schema, the one with server_host, made anew here and filled with rows
-- alone. migrate.sh applies this to the schema `fresh`, where the image's own
-- pg.new.sql has just been. The dump's own database, which may hold anything,
-- is restored elsewhere (migrate.sh: restore).

-- of the source, what is not taken: a table (or column) nobody knows with its
-- rows, or with a reason what of a known one could not be read
CREATE TABLE public.left_out (name text, why text, n bigint);
-- accounts nobody can sign in to, there or here
CREATE TABLE public.no_password (username text, server_host text);
-- what this server or its database does not take: messages and PEP items past its bounds, names longer than an index (large: the rows that may be, for migrate_xep0227:past)
CREATE TABLE public.past_bounds (name text, n bigint);
CREATE TABLE public.past_rows (name text, row tid, why text);
-- rows of a domain or a service that is not the source's to give, or that an earlier configuration left in another store
CREATE TABLE public.elsewhere (name text, n bigint);
CREATE FUNCTION fresh.large(x text) RETURNS boolean LANGUAGE sql AS $$
    SELECT octet_length(x) > 262144 OR length(x) - length(replace(x, '<', '')) > 64
$$;

-- the tables of what keeps its data in a place of its own choosing
CREATE FUNCTION fresh.tables_of(module text) RETURNS text[] LANGUAGE sql AS $$
    SELECT CASE module
        WHEN 'ejabberd_auth' THEN ARRAY['users'] WHEN 'mod_roster' THEN ARRAY['rosterusers', 'rostergroups', 'roster_version']
        WHEN 'mod_privacy' THEN ARRAY['privacy_default_list', 'privacy_list', 'privacy_list_data'] WHEN 'mod_offline' THEN ARRAY['spool']
        WHEN 'mod_last' THEN ARRAY['last'] WHEN 'mod_private' THEN ARRAY['private_storage'] WHEN 'mod_vcard' THEN ARRAY['vcard', 'vcard_search']
        WHEN 'mod_muc' THEN ARRAY['muc_room', 'muc_registered', 'muc_room_subscribers'] WHEN 'mod_mam' THEN ARRAY['archive', 'archive_prefs']
        WHEN 'mod_pubsub' THEN ARRAY['pubsub_node', 'pubsub_node_option', 'pubsub_node_owner', 'pubsub_state', 'pubsub_item', 'pubsub_subscription_opt']
        WHEN 'mod_push' THEN ARRAY['push_session'] WHEN 'mod_announce' THEN ARRAY['motd'] WHEN 'mod_shared_roster' THEN ARRAY['sr_group', 'sr_user']
        WHEN 'mod_auth_fast' THEN ARRAY['auth_fast_tokens'] WHEN 'mod_invites' THEN ARRAY['invite_token'] WHEN 'mod_tombstones' THEN ARRAY['tombstones']
        WHEN 'mod_apush' THEN ARRAY['apush_sibling'] WHEN 'mod_client_access' THEN ARRAY['client_access'] ELSE '{}' END::text[]
$$;

-- shape(DOMAIN): every table, empty. A column an older source has not gets a
-- value of its own: DOMAIN for whose the row is (NULL with several domains:
-- a source without the column is refused then), nothing, or no
CREATE FUNCTION fresh.shape(domain text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE t record; c record;
BEGIN
    FOR t IN SELECT relname AS name FROM pg_class WHERE relnamespace = 'fresh'::regnamespace AND relkind = 'r' LOOP
        EXECUTE format('CREATE TABLE public.%I (LIKE fresh.%I INCLUDING DEFAULTS)', t.name, t.name);
        FOR c IN SELECT f.column_name AS name, f.data_type AS type, f.is_nullable = 'YES' AS free, f.column_default AS def
                 FROM information_schema.columns f WHERE f.table_schema = 'fresh' AND f.table_name = t.name LOOP
            CONTINUE WHEN c.def LIKE 'nextval%';
            IF c.name = 'server_host' THEN
                IF domain IS NOT NULL THEN EXECUTE format('ALTER TABLE public.%I ALTER server_host SET DEFAULT %L', t.name, domain); END IF;
            -- (when it was made nobody knows; the same at every run)
            ELSIF c.type LIKE 'timestamp%' THEN EXECUTE format('ALTER TABLE public.%I ALTER %I SET DEFAULT ''epoch''', t.name, c.name);
            ELSIF c.def IS NULL AND NOT c.free THEN
                EXECUTE format('ALTER TABLE public.%I ALTER %I SET DEFAULT %s', t.name, c.name,
                    CASE WHEN c.type = 'boolean' THEN 'false' WHEN c.type IN ('smallint', 'integer', 'bigint', 'numeric') THEN '0' ELSE '''''' END);
            END IF;
        END LOOP;
    END LOOP;
END $$;

-- kinds(): before 25.03 the kind of a password was in its text
CREATE FUNCTION fresh.kinds() RETURNS void LANGUAGE sql AS $$
    UPDATE public.users SET type = CASE WHEN iterationcount = 0 THEN 1 WHEN password LIKE 'sha256:%' THEN 3 WHEN password LIKE 'sha512:%' THEN 4 ELSE 2 END,
        password = CASE WHEN iterationcount > 0 THEN regexp_replace(password, '^sha(256|512):', '') ELSE password END;
$$;

-- empty(): an empty password lets nobody in at the source; keys made of it would let everybody in here.
-- Nor is a hash taken that would cost this server or a client a million rounds and more at each sign-in
CREATE FUNCTION fresh.empty() RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.no_password SELECT username, server_host FROM public.users WHERE type = 1 AND password = '' OR type <> 1 AND iterationcount NOT BETWEEN 1 AND 1000000;
    DELETE FROM public.users WHERE type = 1 AND password = '' OR type <> 1 AND iterationcount NOT BETWEEN 1 AND 1000000;
    DELETE FROM public.no_password n USING public.users u WHERE (n.username, n.server_host) = (u.username, u.server_host);
$$;

-- orphans(): what belongs to a node, a list or a room that is not here
CREATE FUNCTION fresh.orphans() RETURNS void LANGUAGE sql AS $$
    DELETE FROM public.pubsub_node_option o WHERE NOT EXISTS (SELECT 1 FROM public.pubsub_node p WHERE p.nodeid = o.nodeid);
    DELETE FROM public.pubsub_node_owner o WHERE NOT EXISTS (SELECT 1 FROM public.pubsub_node p WHERE p.nodeid = o.nodeid);
    DELETE FROM public.pubsub_state o WHERE NOT EXISTS (SELECT 1 FROM public.pubsub_node p WHERE p.nodeid = o.nodeid);
    DELETE FROM public.pubsub_item o WHERE NOT EXISTS (SELECT 1 FROM public.pubsub_node p WHERE p.nodeid = o.nodeid);
    DELETE FROM public.privacy_list_data d WHERE NOT EXISTS (SELECT 1 FROM public.privacy_list p WHERE p.id = d.id);
    DELETE FROM public.muc_room_subscribers s WHERE NOT EXISTS (SELECT 1 FROM public.muc_room r WHERE (r.name, r.host) = (s.room, s.host));
$$;

-- too_long(): PostgreSQL's indexes take 2704 bytes a row, and one that is
-- longer ends the whole import; any correspondent can send such an id. Mnesia
-- has no such bound, nor has a server with other indexes. What this server
-- has an index on is measured, every index of its schema. An origin-id that is
-- too long stays in its message, and only its column goes.
CREATE FUNCTION fresh.too_long() RETURNS void LANGUAGE plpgsql AS $$
DECLARE t record; n bigint;
BEGIN
    UPDATE public.archive SET origin_id = '' WHERE octet_length(origin_id) > 1000;
    FOR t IN SELECT c.relname AS name, string_agg(DISTINCT format('(%s) > 2600', x.sum), ' OR ') AS cond
             FROM pg_class c JOIN pg_index i ON i.indrelid = c.oid,
                 LATERAL (SELECT string_agg(format('coalesce(octet_length(%I::text), 0)', a.attname), ' + ') AS sum
                          FROM pg_attribute a WHERE a.attrelid = c.oid AND a.attnum = ANY (i.indkey::int2[]) AND a.atttypid IN ('text'::regtype, 'varchar'::regtype)) x
             WHERE c.relnamespace = 'fresh'::regnamespace AND x.sum IS NOT NULL GROUP BY 1 LOOP
        EXECUTE format('DELETE FROM public.%I WHERE %s', t.name, t.cond);
        GET DIAGNOSTICS n = ROW_COUNT;
        IF n > 0 THEN INSERT INTO public.past_bounds VALUES (t.name, n); END IF;
    END LOOP;
    -- (and what belonged to a node, a list or a room that went)
    DELETE FROM public.pubsub_item o WHERE NOT EXISTS (SELECT 1 FROM public.pubsub_node p WHERE p.nodeid = o.nodeid);
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n > 0 THEN INSERT INTO public.past_bounds VALUES ('pubsub_item', n); END IF;
    PERFORM fresh.orphans();
END $$;

-- only(DOMAINS, SERVICES, ROOMS): what is of another domain or service than the
-- export was told to take goes, in the tables that do not name one too, and is
-- counted. SERVICES are the source's own pubsub services, ROOMS its rooms'
-- (each below one of its domains: migrate.sh), whatever a row says of itself.
CREATE FUNCTION fresh.only(domains text[], services text[], rooms text[]) RETURNS void LANGUAGE plpgsql AS $$
DECLARE t record; n bigint;
BEGIN
    FOR t IN SELECT table_name AS name, format('server_host <> ALL (%L::text[])', domains) AS cond FROM information_schema.columns WHERE table_schema = 'public' AND column_name = 'server_host'
            AND table_name <> 'no_password'
        UNION ALL VALUES ('muc_room', format('host <> ALL (%L::text[])', rooms)),
            -- (a nick of the service's, or of one room)
            ('muc_registered', format('split_part(host, ''@'', CASE WHEN host LIKE ''%%@%%'' THEN 2 ELSE 1 END) <> ALL (%L::text[])', rooms)),
            ('archive', format('username LIKE ''%%@%%'' AND split_part(username, ''@'', 2) <> ALL (%L::text[])', rooms)),
            ('pubsub_node', format('NOT (host = ANY (%L::text[]) OR host LIKE ''%%@%%'' AND split_part(split_part(host, ''/'', 1), ''@'', 2) = ANY (%L::text[]))', services, domains)) LOOP
        EXECUTE format('DELETE FROM public.%I WHERE %s', t.name, t.cond);
        GET DIAGNOSTICS n = ROW_COUNT;
        IF n > 0 THEN INSERT INTO public.elsewhere VALUES (t.name, n); END IF;
    END LOOP;
    PERFORM fresh.orphans();
END $$;

-- past(): what the server would not take from a client either stays behind, counted
CREATE FUNCTION fresh.leave_past() RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.past_bounds SELECT name, count(*) FROM public.past_rows WHERE why = 'past' GROUP BY name;
    INSERT INTO public.left_out SELECT name, 'it cannot be read', count(*) FROM public.past_rows WHERE why = 'bad' GROUP BY name;
    DELETE FROM public.archive_prefs t USING public.past_rows p WHERE p.name = 'archive_prefs' AND t.ctid = p.row;
    DELETE FROM public.muc_room_subscribers t USING public.past_rows p WHERE p.name = 'muc_room_subscribers' AND t.ctid = p.row;
    DELETE FROM public.sr_group t USING public.past_rows p WHERE p.name = 'sr_group' AND t.ctid = p.row;
    DELETE FROM public.pubsub_node_option t USING public.past_rows p WHERE p.name = 'pubsub_node_option' AND t.ctid = p.row;
    DELETE FROM public.archive t USING public.past_rows p WHERE p.name = 'archive' AND t.ctid = p.row;
    DELETE FROM public.spool t USING public.past_rows p WHERE p.name = 'spool' AND t.ctid = p.row;
    DELETE FROM public.pubsub_item t USING public.past_rows p WHERE p.name = 'pubsub_item' AND t.ctid = p.row;
    DROP TABLE public.past_rows;
$$;

-- settle(DOMAINS): after Mnesia's rows and the passwords' hashes came
CREATE FUNCTION fresh.settle(domains text[]) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    -- (a source that was not read, or whose accounts are elsewhere, is not an empty one)
    IF NOT EXISTS (SELECT 1 FROM public.users WHERE server_host = ANY (domains)) THEN
        RAISE EXCEPTION 'there is no account in it: the accounts are kept elsewhere, or were not read';
    END IF;
    DELETE FROM public.users WHERE type = 1;
    DELETE FROM public.users a USING public.users b WHERE (a.server_host, a.username, a.type) = (b.server_host, b.username, b.type) AND a.ctid > b.ctid;
    DELETE FROM public.push_session a USING public.push_session b
        WHERE (a.server_host, a.username, a.service, a.node) = (b.server_host, b.username, b.service, b.node) AND (a.timestamp, a.ctid) < (b.timestamp, b.ctid);
    -- Mnesia's waiting messages came with their time as the number
    UPDATE public.spool s SET seq = x.n FROM (SELECT ctid AS row, row_number() OVER (ORDER BY seq, ctid) AS n FROM public.spool) x
        WHERE s.ctid = x.row AND EXISTS (SELECT 1 FROM public.spool WHERE seq > 1000000000000);
    -- (a source's own numbers get a hundred million places on the target: one that has gone past them is numbered anew)
    IF greatest((SELECT max(nodeid) FROM public.pubsub_node), (SELECT max(stateid) FROM public.pubsub_state), (SELECT max(id) FROM public.privacy_list)) >= 100000000 THEN
        CREATE TEMP TABLE nodes AS SELECT nodeid AS was, row_number() OVER (ORDER BY nodeid) AS n FROM public.pubsub_node;
        UPDATE public.pubsub_node t SET nodeid = x.n FROM nodes x WHERE t.nodeid = x.was;
        UPDATE public.pubsub_node_option t SET nodeid = x.n FROM nodes x WHERE t.nodeid = x.was;
        UPDATE public.pubsub_node_owner t SET nodeid = x.n FROM nodes x WHERE t.nodeid = x.was;
        UPDATE public.pubsub_item t SET nodeid = x.n FROM nodes x WHERE t.nodeid = x.was;
        UPDATE public.pubsub_state t SET nodeid = x.n FROM nodes x WHERE t.nodeid = x.was;
        UPDATE public.pubsub_state t SET stateid = x.n FROM (SELECT ctid AS row, row_number() OVER (ORDER BY stateid) AS n FROM public.pubsub_state) x WHERE t.ctid = x.row;
        CREATE TEMP TABLE lists AS SELECT id AS was, row_number() OVER (ORDER BY id) AS n FROM public.privacy_list;
        UPDATE public.privacy_list t SET id = x.n FROM lists x WHERE t.id = x.was;
        UPDATE public.privacy_list_data t SET id = x.n FROM lists x WHERE t.id = x.was;
    END IF;
END $$;
