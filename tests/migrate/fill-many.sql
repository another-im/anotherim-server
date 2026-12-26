-- More people of :D in the rig's ejabberd source (tests/migrate.sh), password pw: many1@ to
-- many:MANY@, each in contact with the next and with a message from there; :ONE,
-- who is in this source alone; and talker@ with an archive of :HUGE messages.
SELECT count(*) > 0 AS multi FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'server_host' \gset
\if :multi
SELECT format('ALTER TABLE %I ALTER server_host SET DEFAULT %L', t, :'D') FROM unnest(ARRAY['users', 'rosterusers', 'archive']) t \gexec
\endif
CREATE TEMP TABLE p AS SELECT 'many' || i AS u, 'many' || (i % :MANY + 1) || '@' || :'D' AS o FROM generate_series(1, :MANY) i;
INSERT INTO users (username, type, password) SELECT u, 1, 'pw' FROM p UNION ALL SELECT x, 1, 'pw' FROM (VALUES (:'ONE'), (CASE WHEN :HUGE > 0 THEN 'talker' ELSE '' END)) v (x) WHERE x <> '';
INSERT INTO rosterusers (username, jid, nick, subscription, approved, ask, askmessage, server, subscribe, type) SELECT u, o, '', 'B', false, 'N', '', 'N', '', 'item' FROM p;
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id)
SELECT u, 1695000000000000 + row_number() OVER () * 1000003, o || '/p', o, format('<message xmlns=''jabber:client'' type=''chat'' from=''%s/p'' to=''%s@%s''><body>good morning</body></message>', o, u, :'D'), 'good morning', 'chat', '', '' FROM p
UNION ALL SELECT 'talker', 1500000000000000 + i * 90000001::bigint, 'ann@' || :'D' || '/p', 'ann@' || :'D', format('<message xmlns=''jabber:client'' type=''chat'' id=''t%s'' from=''ann@%s/p'' to=''talker@%s''><body>talk %s, %s</body></message>', i, :'D', :'D', i, repeat('word ', 60)), 'talk ' || i, 'chat', '', ''
FROM generate_series(1, :HUGE) i;
