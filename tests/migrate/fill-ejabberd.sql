-- What the rig's ejabberd source (tests/migrate.sh) gets beside what clients
-- make: rows past this ejabberd's own commands. :D the domain, :BIG how many
-- messages the large archive has; :OTHERS the domains of other sources, whose
-- people were in contact with these; :MIXED t when only the archive is in SQL.
SELECT set_config('rig.d', :'D', false), set_config('rig.big', :'BIG', false);
-- the schema of several domains: every row here is of :D
SELECT count(*) > 0 AS multi FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'archive' AND column_name = 'server_host' \gset
\if :multi
SELECT format('ALTER TABLE %I ALTER server_host SET DEFAULT %L', t, :'D') FROM unnest(ARRAY['archive', 'push_session', 'last']) t \gexec
\endif
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id)
SELECT 'idle', 1690000000000000 + i * 5000000::bigint, 'ann@' || :'D' || '/phone', 'ann@' || :'D',
    format('<message xmlns=''jabber:client'' type=''chat'' id=''b%s'' from=''ann@%s/phone'' to=''idle@%s''><body>message %s</body></message>', i, :'D', :'D', i),
    'message ' || i, 'chat', '', ''
FROM generate_series(1, :BIG) i;
-- what two people of two servers said, each server's copy
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id)
SELECT x.owner, 1690000000000010 + row_number() OVER (), x.peer, split_part(x.peer, '/', 1),
    format('<message xmlns=''jabber:client'' type=''chat'' from=''ann@%s/phone'' to=''bob@%s''><body>before the move, to %s</body></message>', x.a, x.b, x.b), 'before the move, to ' || x.b, 'chat', '', ''
FROM regexp_split_to_table(:'OTHERS', ' ') o, LATERAL (VALUES ('ann', 'bob@' || o, :'D', o), ('bob', 'ann@' || o || '/phone', o, :'D')) x (owner, peer, a, b) WHERE o <> '';
-- awkward text; a deleted account's leftovers
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id) VALUES
('ann', 1690000000000001, 'bob@' || :'D', 'bob@' || :'D', E'<message xmlns=''jabber:client'' type=''chat'' from=''bob@' || :'D' || E'/pc'' to=''ann@' || :'D' || E'''><body>строка\nс &quot;кавычками&quot; \\ \t😀</body></message>',
    E'строка\nс "кавычками" \\ \t😀', 'chat', '', 'o-1'),
('deleted', 1690000000000002, 'bob@' || :'D', 'bob@' || :'D', '<message xmlns=''jabber:client''><body>left behind</body></message>', 'left behind', 'chat', '', '');
\if :MIXED
\quit
\endif
DELETE FROM last WHERE username = 'ann' AND to_jsonb(last) ->> 'server_host' IS NOT DISTINCT FROM CASE WHEN :'multi' = 't' THEN :'D' END;
INSERT INTO push_session (username, timestamp, service, node, xml) VALUES ('ann', 1690000000000003, 'push.far.example', 'n1', '');
INSERT INTO last (username, seconds, state) VALUES ('ann', '1690000100', '');
-- an invitation that would set ann's password for whoever has its link: it stays behind
SELECT count(*) > 0 AS invites FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'invite_token' \gset
\if :invites
\if :multi
SELECT format('ALTER TABLE invite_token ALTER server_host SET DEFAULT %L', :'D') \gexec
\endif
INSERT INTO invite_token (token, username, type, account_name) VALUES ('t-' || :'D', 'bob', 'T', 'ann');
\endif
-- tables of modules beside ejabberd's own: one the target knows, one nobody does
CREATE TABLE IF NOT EXISTS tombstones (username text NOT NULL, server_host text NOT NULL DEFAULT '', deleted_at bigint NOT NULL);
INSERT INTO tombstones VALUES ('longgone', CASE WHEN :'multi' = 't' THEN :'D' ELSE '' END, 1690000000);
CREATE TABLE IF NOT EXISTS old_module (username text, thing text);
INSERT INTO old_module SELECT * FROM (VALUES ('ann', 'x'), ('bob', 'y')) v WHERE NOT EXISTS (SELECT 1 FROM old_module);
