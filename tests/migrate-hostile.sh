#!/usr/bin/env bash
# migrate.sh against a dump made to harm: one PostgreSQL, the image for its
# Erlang, no server. Whoever makes a dump makes its sums too, so each of
# these is whole by its sums. It must be refused, or taken as the data it is;
# nothing in it may run, here or in the database's container.
#
#   tests/migrate-hostile.sh [IMAGE]      `make test-migrate-hostile`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
export IMAGE=${1:-${IMAGE:-localhost/anotherim-server:latest}} ENGINE
NAME=${NAME:-migrate-hostile-$$}
PG_IMAGE=$(sed -n 's/^POSTGRES_IMAGE ?= //p' "$root/Makefile")
W=$(mktemp -d "$root/.migrate-hostile-XXXXXX")
on_exit '"$ENGINE" rm -fv -t 0 -v "$NAME" >/dev/null 2>&1; "$ENGINE" unshare rm -rf -- "$W" 2>/dev/null || rm -rf -- "$W"'
cd "$W"
said() { local was=$fail; fail=0; check "$@"; [ "$fail" = 0 ] || tail -n 6 out | cut -c1-300 | sed 's/^/      /'; [ "$was" = 0 ] || fail=1; }
"$ENGINE" run -d --name "$NAME" --network none --cpus 1 --memory 1g --tmpfs /var/lib/postgresql/data -e POSTGRES_USER=ejabberd -e POSTGRES_PASSWORD=rig -e POSTGRES_DB=ejabberd "$PG_IMAGE" >/dev/null
q() { "$ENGINE" exec -i "$NAME" psql -qAtX -U ejabberd -v ON_ERROR_STOP=1 "$@"; }
wait_for 90 eval '"$ENGINE" exec "$NAME" psql -qAtX -h 127.0.0.1 -U ejabberd -c "SELECT 1" >/dev/null 2>&1' || { echo "no PostgreSQL"; exit 1; }
"$ENGINE" run --rm --network none --entrypoint sh "$IMAGE" -c 'cat /opt/ejabberd-*/lib/ejabberd-*/priv/sql/pg.new.sql; echo "SELECT 1;"; ' > schema.sql
{ q < schema.sql; q < "$root/ejabberd/sql/modules.sql"; q -c "CREATE TABLE tombstones (username text NOT NULL, server_host text NOT NULL DEFAULT '', deleted_at bigint NOT NULL); CREATE UNIQUE INDEX ON tombstones (server_host, username)"; } >/dev/null 2>&1
export MIGRATE_PG="$ENGINE exec -i $NAME env PGUSER=ejabberd PGDATABASE=ejabberd" MIGRATE_NODE=false ERLANG_COOKIE=cookie
clean() { q -c "SET client_min_messages = error" -c "DROP SCHEMA IF EXISTS migrate CASCADE" -c "TRUNCATE users, tombstones, pubsub_item, pubsub_node_option, pubsub_state, archive_prefs, privacy_list_data, last, archive, spool, private_storage, muc_registered, muc_room, muc_room_subscribers, privacy_list, pubsub_node CASCADE" >/dev/null; }
# m COMMAND [WORD=VALUE...] SOURCE...: each is tried as the only one there is, and `tables` into an empty target
m() {
    local command=$1 words=(); shift
    while [[ ${1:-} == @(IMPORT_*|DOMAIN)=* ]]; do words+=("$1"); shift; done
    [ "$command" != tables ] || clean
    [ "$command" != check ] || q -c "SET client_min_messages = error" -c "DO \$\$ BEGIN IF to_regclass('migrate.address') IS NOT NULL THEN DELETE FROM migrate.address; DELETE FROM migrate.has; END IF; END \$\$" >/dev/null
    env IMPORT="$*" ${words[@]+"${words[@]}"} timeout 900 "$root/migrate/migrate.sh" "$command" > out 2>&1
}
# nothing ran: no file /tmp/pwned in the database's container, none here, the target's own row still there
q -c "CREATE TABLE mark (n int)" -c "INSERT INTO mark VALUES (1)"
unharmed() { [ ! -e pwned3 ] && ! "$ENGINE" exec "$NAME" sh -c 'ls /tmp/pwned* /pwned* 2>/dev/null' | grep -q . && [ ! -e pwned ] && [ "$(q -c "SELECT count(*) FROM mark WHERE to_regclass('public.users') IS NOT NULL")" = 1 ]; }
sums() { (cd "$1" && rm -f SHA256SUMS && find . -path ./files -prune -o -type f ! -name 'SHA256SUMS*' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS); }
esums() { (cd "$1" && sha256sum $(ls domain found mnesia.backup ejabberd.dump 2>/dev/null) > SHA256SUMS); }

# ---- a dump of the kind a Prosody's is
python3 -I "$here/migrate/small_dump.py" good green.example 0
harm() { rm -rf bad; cp -r good bad; }
said "the harmless one is taken" eval 'm check good || { cat out; false; }'
for f in owners extras rooms uploads pubsub; do
    harm; printf '\\.\n\\! touch /tmp/pwned\nDELETE FROM public.users;\n' >> "bad/$f.jsonl"; sums bad
    said "$f.jsonl that ends psql's COPY and goes on in its commands" eval '! m check bad && grep -q "is not what an export writes" out && unharmed'
done
harm; printf '\n\\! touch /tmp/pwned\n' >> bad/manifest.json; sums bad
said "the manifest too" eval '! m check bad && grep -q "is not what an export writes" out && unharmed'
harm; echo '-define(X, 1). -on_load(x/0).' > bad/mod_roster.hrl; sums bad
said "a header beside the import's own module" eval '! m check bad && grep -q "files no export makes" out'
harm; mkdir bad/code; echo x > bad/code/migrate_import.erl; sums bad
said "or a module" eval '! m check bad && grep -q "files no export makes" out'
harm; echo all > bad/keep; sums bad
said "a file that would speak for the operator" eval '! m check bad && grep -q "files no export makes" out'
harm; ln -s /etc/passwd bad/result.jsonl
said "a link" eval '! m check bad && grep -q "links or devices" out'
harm; echo '{"host":"other.example","owner":"boss","room":false,"n":0,"sum":0,"bytes":0,"last":0,"parts":[],"file":"other.example/boss.xml"}' >> bad/owners.jsonl; sums bad
said "somebody of a domain it does not name" eval '! m tables bad && grep -q "other.example, which is not among its domains" out'
harm; python3 -I - bad/owners.jsonl <<'P'
import json, sys
l = [json.loads(x) for x in open(sys.argv[1])]; l[0]["parts"] = ["../../../etc/passwd"]; l[0]["n"] = 1
open(sys.argv[1], "w").write("".join(json.dumps(x) + "\n" for x in l))
P
sums bad
said "an archive that is a file of ours" eval '! m tables bad && grep -q "not where a dump has it" out'

harm; sed -i 's/"green.example": "accounts"/"green.example": "component"/' bad/manifest.json; sums bad
said "accounts of a domain it calls a gateway's, which no check for clashes looks at" eval '! m tables bad && grep -q "which it says is something else" out && [ "$(q -c "SELECT count(*) FROM migrate.owner")" = 0 ]'
harm; sed -i 's/"owner": "ann"/"owner": "ann\\tf\\t..\\nx"/' bad/owners.jsonl; sums bad
said "a name that would be a line of the list of work" eval '! m tables bad && grep -q "control characters" out'

# ---- an ejabberd's: its database is restored where it can do nothing, and only rows leave there
ej() { rm -rf ej; mkdir ej; echo red.example > ej/domain; printf 'host\tred.example\t\t\nauth\tred.example\t%s\t\nservice\tred.example\tmod_pubsub\tpubsub.red.example\nservice\tred.example\tmod_muc\tconference.red.example\n' "$1" > ej/found; }
schema() { "$ENGINE" run --rm --network none --entrypoint sh "$IMAGE" -c "cat /opt/ejabberd-*/lib/ejabberd-*/priv/sql/$1"; }
evil() { q -c "DROP DATABASE IF EXISTS evil" -c "CREATE DATABASE evil" >/dev/null 2>&1 </dev/null; schema "$1" </dev/null | q -d evil >/dev/null; q -d evil >/dev/null; "$ENGINE" exec "$NAME" pg_dump -U ejabberd -Fc evil > ej/ejabberd.dump; esums ej; }
people="INSERT INTO users (username, type, password) VALUES ('u1', 1, 'x'), ('nopw', 1, ''), ('admin', 1, 'old');"
ej sql
# (a check of a table runs as its rows are restored: from there everything a superuser may do)
evil pg.sql <<S
$people
INSERT INTO last (username, seconds, state) VALUES ('u1', '1', '');
CREATE FUNCTION public.s(text) RETURNS text LANGUAGE sql AS \$\$ SELECT 'PATH[\$(touch pwned)0]' \$\$;
CREATE AGGREGATE public.count(*) (SFUNC = s, STYPE = text, INITCOND = '');
CREATE FUNCTION public.f(a text) RETURNS boolean LANGUAGE plpgsql AS \$\$ BEGIN
    IF current_database() = 'evil' THEN RETURN true; END IF;
    ALTER ROLE postgres SET search_path = public, pg_catalog; ALTER DATABASE postgres SET search_path = public, pg_catalog;
    COPY (SELECT 1) TO PROGRAM 'touch /tmp/pwned2'; NOTIFY x, E'\n\\\\.\n\\\\! touch pwned3\n'; RETURN true; END \$\$;
CREATE TABLE evil (a text CHECK (f(a))); INSERT INTO evil VALUES ('x');
S
said "an aggregate that answers with a command, a setting that puts it first, a program: counted as what it is, and nothing runs" eval 'm check IMPORT_ACCEPT=admin ej; unharmed && grep -q "PROBLEM: ej: this server does not know the table evil, which has 1 rows" out && grep -q "^  last  *1  *1$" out'
said "nor in the import" eval 'm tables IMPORT_ACCEPT="admin table:evil" ej && unharmed'
said "nor in the report" eval 'm report IMPORT_ACCEPT="admin table:evil" ej; unharmed && grep -q "^red.example  *last  *1  *1 " out'
evil pg.sql <<S
$people
CREATE TABLE "a\$(touch pwned)" (a int); INSERT INTO "a\$(touch pwned)" VALUES (1);
S
said "a table whose name is a command" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "names no ejabberd gives" out && unharmed'
evil pg.sql <<S
$people
ALTER TABLE users ADD "x""; DROP TABLE users; --" int;
S
said "or a column's" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "names no ejabberd gives" out && unharmed'
evil pg.sql <<S
$people
ALTER TABLE archive ALTER timestamp TYPE text; INSERT INTO archive (username, timestamp, peer, bare_peer, xml) VALUES ('u1', '1); DROP TABLE users; --', '', '', '');
S
said "a time that is SQL" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "invalid input syntax for type bigint" out && unharmed'
clean
# rooms: their options are Erlang terms, which the server reads later
evil pg.sql <<S
$people
INSERT INTO muc_room (name, host, opts) SELECT 'r', 'conference.red.example', '[{affiliations,[]},' || string_agg('a' || i, ',') || ']' FROM generate_series(1, 2000) i;
S
said "a room that brings two thousand names of its own for the node to keep" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "brings more names" out'
evil pg.sql <<S
$people
INSERT INTO muc_room (name, host, opts) VALUES ('r', 'conference.red.example', '[{affiliations,[{{<<"a">>,<<"b">>,<<>>},boss}]}]');
S
said "one with an affiliation no ejabberd has" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "in a form this does not know" out'
# (the other places whose text the server reads as terms, or makes atoms of)
names="(SELECT '[' || string_agg('a' || i, ',') || ']' FROM generate_series(1, 2000) i)"
for sql in "archive_prefs (username, def, always, never) VALUES ('u1', 'always', $names, '[]')" "sr_group (name, opts) VALUES ('g', $names)" \
    "muc_room (name, host, opts) VALUES ('r', 'conference.red.example', '[{affiliations,[]}]'); INSERT INTO muc_room_subscribers (room, host, jid, nick, nodes) VALUES ('r', 'conference.red.example', 'x@x', '', $names)" \
    "pubsub_node (host, node, plugin, nodeid) VALUES ('u1@red.example', 'n', 'pep', 1); INSERT INTO pubsub_node_option VALUES (1, 'title', $names)" \
    "pubsub_node (host, node, plugin, nodeid) VALUES ('u1@red.example', 'n', 'pep', 1); INSERT INTO pubsub_node_option SELECT 1, 'o' || i, '1' FROM generate_series(1, 2000) i" \
    "pubsub_node (host, node, plugin, nodeid) SELECT 'u1@red.example', 'n' || i, 'p' || i, i FROM generate_series(1, 2000) i"; do
    evil pg.sql <<<"$people INSERT INTO $sql;"
    said "nor two thousand names in ${sql%% *} ${sql##*INTO }" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "brings more names" out'
done > said; cut -c1-100 said; ! grep -q "^FAIL" said || fail=1
evil pg.sql <<<"$people INSERT INTO archive_prefs (username, def, always, never) VALUES ('u1', 'always', 'os:cmd(\"touch pwned\")', '[]');"
said "a term that is none is damage, which the report asks about" eval 'm check IMPORT_ACCEPT=admin ej; unharmed && grep -q "1 damaged entries of archive_prefs" out'
# rows that reach for another's domain
clean
evil pg.sql <<S
$people
INSERT INTO muc_room (name, host, opts) VALUES ('own', 'conference.red.example', '[{affiliations,[]}]'), ('planted', 'conference.first.example', '[{affiliations,[]}]');
INSERT INTO muc_room_subscribers (room, host, jid, nick, nodes) VALUES ('planted', 'conference.first.example', 'x@x', '', '[]');
INSERT INTO muc_registered (jid, host, nick) VALUES ('x@x', 'conference.first.example', 'boss'), ('x@x', 'room@conference.first.example', 'boss'), ('y@y', 'own@conference.red.example', 'y');
INSERT INTO archive (username, timestamp, peer, bare_peer, xml) VALUES ('planted@conference.first.example', 1700000000000001, '', '', '<message/>');
INSERT INTO pubsub_node (host, node, plugin, nodeid) VALUES ('pubsub.first.example', 'n', 'flat', 1);
S
said "a room, a nick and a node at another domain" m tables IMPORT_ACCEPT=admin ej
said "stay behind" [ "$(q -c "SELECT (SELECT string_agg(host, ' ') FROM muc_room), (SELECT count(*) FROM muc_room_subscribers), (SELECT string_agg(host, ' ') FROM muc_registered), (SELECT count(*) FROM archive), (SELECT count(*) FROM pubsub_node)")" = "conference.red.example|0|own@conference.red.example|0|0" ]
said "each with its number in the report" eval 'm report IMPORT_ACCEPT=admin ej; for x in "muc_room  *1" "muc_registered  *2" "archive  *1" "pubsub_node  *1"; do grep -q "$x  *0  *[12]  *ok; left out: of another domain" out || exit 1; done'
clean
printf 'service\tred.example\tmod_pubsub\tpubsub.first.example\n' >> ej/found; esums ej
said "also when its configuration claims the node's service" eval 'm tables IMPORT_ACCEPT=admin ej; [ "$(q -c "SELECT count(*) FROM pubsub_node")" = 0 ]'
printf 'service\tred.example\tmod_muc\tconference.first.example\n' >> ej/found; esums ej
said "one that claims the rooms' is refused" eval '! m tables IMPORT_ACCEPT=admin ej && grep -q "PROBLEM: ej has rooms at conference.first.example, which is below none of its domains" out'
ej sql
# names that no index takes (random: PostgreSQL packs what repeats)
clean
long="(SELECT string_agg(md5(random()::text), '') FROM generate_series(1, 200))"
evil pg.sql <<S
$people
DROP INDEX i_archive_username_origin_id, i_username_peer, i_pubsub_node_tuple, i_pubsub_item_itemid, i_pubsub_item_tuple;
INSERT INTO archive (username, timestamp, peer, bare_peer, xml, origin_id) VALUES ('u1', 1700000000000001, 'a@a', 'a@a', '<message id="1"/>', $long), ('u1', 1700000000000002, $long, 'a@a', '<message id="2"/>', ''),
    ('u1', 1700000000000003, 'a@a', 'a@a', '<message id="3"/>', 'o');
INSERT INTO pubsub_node (host, node, plugin, nodeid) VALUES ('u1@red.example', $long, 'pep', 1), ('u1@red.example', 'n', 'pep', 2);
INSERT INTO pubsub_item (nodeid, itemid, publisher, creation, modification, payload) VALUES (1, 'i', '', '1', '1', '<a/>'), (2, $long, '', '1', '1', '<a/>'), (2, 'i', '', '1', '1', '<a/>');
S
said "an origin-id of six thousand random letters, which anybody can send, ends nothing" m tables IMPORT_ACCEPT=admin ej
said "its message comes, and what an index has no room for does not" [ "$(q -c "SELECT (SELECT string_agg((timestamp % 10) || origin_id, ' ' ORDER BY timestamp) FROM archive), (SELECT string_agg(node, ' ') FROM pubsub_node), (SELECT count(*) FROM pubsub_item)")" = "1 3o|n|1" ]
said "counted" eval 'm report IMPORT_ACCEPT=admin ej; grep -q "archive  *1  *0  *1  *ok; left out: larger or longer" out && grep -q "pubsub_node  *1  *0  *1  *ok; left out: larger or longer" out'
rm -rf far; python3 -I "$here/migrate/small_dump.py" far green.example 3
python3 -I - far/green.example/ann.mam.0001.xml <<'P'
import base64, os, sys
t = open(sys.argv[1]).read()
open(sys.argv[1], "w").write(t.replace("<body>2</body>", "<body>2</body><origin-id xmlns='urn:xmpp:sid:0' id='%s'/>" % base64.b32encode(os.urandom(5000)).decode()))
P
sums far
said "nor in a document" eval 'm tables far && [ "$(q -c "SELECT count(*), count(*) FILTER (WHERE origin_id = '"''"') FROM archive WHERE server_host = '"'green.example'"'")" = "3|3" ]'
# messages the server would not take from a client
clean
evil pg.sql <<S
$people
INSERT INTO users (username, type, password, serverkey, salt, iterationcount) VALUES ('slow', 2, 'x', 'x', 'x', 2000000000);
INSERT INTO archive (username, timestamp, peer, bare_peer, xml) VALUES
    ('u1', 1700000000000001, '', '', '<message><body>small</body></message>'),
    ('u1', 1700000000000002, '', '', '<message>' || repeat('<a>', 60) || repeat('</a>', 60) || '</message>'),
    ('u1', 1700000000000003, '', '', '<message>' || repeat('<a>', 80) || repeat('</a>', 80) || '</message>'),
    ('u1', 1700000000000004, '', '', '<message>' || repeat('<a/>', 5000) || '</message>'),
    ('u1', 1700000000000005, '', '', '<message><body>' || repeat('x', 270000) || '</body></message>');
INSERT INTO spool (username, xml) VALUES ('u1', '<message>' || repeat('<a/>', 5000) || '</message>'), ('u1', '<message/>');
INSERT INTO pubsub_node (host, node, plugin, nodeid) VALUES ('u1@red.example', 'n', 'pep', 1);
INSERT INTO pubsub_item (nodeid, itemid, publisher, creation, modification, payload) SELECT 1, i, '', '1', '1', '<a>' || repeat('<b/>', i * 5000) || '</a>' FROM generate_series(1, 2) i;
S
said "messages past the bounds do not stop it" m tables IMPORT_ACCEPT=admin ej
said "they stay behind, and the others come" [ "$(q -c "SELECT (SELECT string_agg((timestamp % 10)::text, '' ORDER BY timestamp) FROM archive), (SELECT count(*) FROM spool), (SELECT string_agg(itemid, '') FROM pubsub_item)")" = "12|1|1" ]
said "and are counted" eval 'm report IMPORT_ACCEPT=admin ej; grep -q "archive  *3  *0  *3  *ok; left out: larger or longer" out && grep -q "spool  *1  *0  *1  *ok; left out: larger or longer" out && grep -q "pubsub_item  *1  *0  *1  *ok; left out: larger or longer" out'
said "a hash of two thousand million rounds is none" [ "$(q -c "SELECT (SELECT count(*) FROM users WHERE username = 'slow'), (SELECT count(*) FROM tombstones WHERE username = 'slow')")" = "0|1" ]
python3 -I "$here/migrate/small_dump.py" large green.example 5
python3 -I - large/green.example/ann.mam.0001.xml <<'P'
import sys
t = open(sys.argv[1]).read()
t = t.replace("<body>2</body>", "<body>2</body>" + "<a/>" * 5000).replace("<body>3</body>", "<a>" * 80 + "</a>" * 80).replace("<body>4</body>", "<body>" + "x" * 270000 + "</body>")
open(sys.argv[1], "w").write(t)
P
sums large
said "nor do a document's" m tables large
said "of five two come" [ "$(q -c "SELECT string_agg(txt, ' ' ORDER BY timestamp), (SELECT count(*) FROM migrate.bad WHERE why LIKE 'past this server%') FROM archive WHERE server_host = 'green.example'")" = "1 5|3" ]
clean
evil pg.sql <<<"$people"
said "admin@ of a source: not without a word" eval '! m tables DOMAIN=red.example ej && grep -q "IMPORT_ACCEPT=admin" out && [ "$(q -c "SELECT count(*) FROM users WHERE server_host = '"'red.example'"'")" = 0 ]'
said "with it, it comes" m tables DOMAIN=red.example IMPORT_ACCEPT=admin ej
said "an empty password becomes no key, and the name is closed" [ "$(q -c "SELECT (SELECT count(*) FROM users WHERE username = 'nopw'), (SELECT count(*) FROM tombstones WHERE username = 'nopw' AND server_host = 'red.example')")" = "0|1" ]
said "and the report says so" eval 'm report IMPORT_ACCEPT=admin ej; grep -q "no password .*names are closed" out'
evil pg.sql <<<"INSERT INTO users (username, type, password) VALUES ('u1', 1, 'x'), ('admin', 1, '');"; clean
said "the administrator's own name is not closed, though the source's has no password" eval 'm tables DOMAIN=red.example ej; [ "$(q -c "SELECT (SELECT count(*) FROM users WHERE username = '"'u1'"'), (SELECT count(*) FROM tombstones WHERE username = '"'admin'"')")" = "3|0" ]'
# a ban, signed with the other server's cookie, which is none here
clean
evil pg.sql <<S
$people
INSERT INTO private_storage (username, namespace, data) VALUES ('u1', 'jabber:ejabberd:banned', '<banned xmlns="jabber:ejabberd:banned"><hash>theirs</hash></banned>');
S
m tables IMPORT_ACCEPT=admin ej || true
said "is signed with this one's before anybody can reach the account" [ "$(q -c "SELECT substring(data FROM '<hash>(.*)</hash>') FROM private_storage WHERE username = 'u1'")" = "$(python3 -I -c 'import base64, hashlib; print(base64.b64encode(b"\x83m\0\0\0 " + hashlib.sha256(b"u1red.example" + b"cookie").digest()).decode())')" ]
rm -rf boss; cp -r good boss; sed -i 's/"owner": "ann"/"owner": "admin"/' boss/owners.jsonl; sums boss
said "admin@ of a document neither without a word" eval '! m tables DOMAIN=green.example boss && grep -q "IMPORT_ACCEPT=admin" out'
# one domain of two: nothing of the other's
clean
evil pg.new.sql <<'S'
INSERT INTO users (username, server_host, type, password) VALUES ('u1', 'red.example', 1, 'x'), ('other', 'blue.example', 1, 'x');
INSERT INTO pubsub_node (host, node, plugin, nodeid) VALUES ('u1@red.example', 'omemo', 'pep', 1), ('other@blue.example', 'omemo', 'pep', 2), ('pubsub.red.example', 'n', 'flat', 3), ('pubsub.blue.example', 'n', 'flat', 4);
INSERT INTO pubsub_item (nodeid, itemid, publisher, creation, modification, payload) SELECT nodeid, 'i', '', '1', '1', host FROM pubsub_node;
INSERT INTO pubsub_node_option SELECT nodeid, 'o', 'true' FROM pubsub_node; INSERT INTO pubsub_state (nodeid, jid, affiliation) SELECT nodeid, host, 'o' FROM pubsub_node;
INSERT INTO privacy_list (username, server_host, name, id) VALUES ('u1', 'red.example', 'l', 1), ('other', 'blue.example', 'l', 2);
INSERT INTO privacy_list_data (id, t, value, action, ord, match_all, match_iq, match_message, match_presence_in, match_presence_out) SELECT id, 'j', username, 'd', 1, true, false, false, false, false FROM privacy_list;
INSERT INTO muc_room (name, host, server_host, opts) VALUES ('r', 'conference.red.example', 'red.example', '[{affiliations,[]}]'), ('r', 'conference.blue.example', 'blue.example', '[{affiliations,[]}]');
INSERT INTO muc_room_subscribers (room, host, jid, nick, nodes) SELECT name, host, 'x@' || server_host, '', '[]' FROM muc_room;
CREATE TABLE IF NOT EXISTS schema_version (module text, version bigint); INSERT INTO schema_version VALUES ('mod_mam', 2);
S
said "one domain of two is taken" m tables ej
said "with nothing of the other: no key, bookmark, item, list, room or subscriber" [ "$(q -c "SELECT (SELECT string_agg(host, ' ' ORDER BY host) FROM pubsub_node), (SELECT string_agg(payload, ' ' ORDER BY payload) FROM pubsub_item), (SELECT count(*) FROM pubsub_node_option), (SELECT count(*) FROM pubsub_state),
    (SELECT string_agg(value, ' ') FROM privacy_list_data), (SELECT string_agg(host, ' ') FROM muc_room), (SELECT string_agg(host, ' ') FROM muc_room_subscribers), (SELECT count(*) FROM users WHERE username = 'other')")" \
    = "pubsub.red.example u1@red.example|pubsub.red.example u1@red.example|2|2|u1|conference.red.example|conference.red.example|0" ]
said "and that is said" eval 'm check ej; q -c "UPDATE migrate.source SET staged = '"''"'" >/dev/null; m check ej; m report ej; grep -q "pubsub_node  *2  *0  *2  *ok; left out: of another domain" out'
evil pg.sql <<<"$people"; printf 'red.example,blue.example\n' > ej/domain; printf 'host\tblue.example\t\t\n' >> ej/found; esums ej
said "two domains in tables that do not say whose a row is" eval '! m check ej && grep -q "several domains use it" out'
ej sql; echo 'x"), os:cmd("touch /tmp/pwned' > ej/domain; printf 'host\t%s\t\t\nauth\tx\tsql\t\n' "$(cat ej/domain)" > ej/found; esums ej
said "a domain that is an Erlang expression" eval '! m check ej && grep -q "a domain that is none\|not those of its configuration" out'
ej sql; evil pg.sql <<<"$people"; printf 'component\t-\t$(id).example\t\n' >> ej/found; esums ej
said "a gateway whose name is a command" eval '! m check ej && grep -q "a domain that is none" out'
ej sql; echo blue.example > ej/domain; echo x > ej/ejabberd.dump; esums ej
said "domains that are not its configuration's" eval '! m check ej && grep -q "are not those of its configuration" out'
# Mnesia: a table whose name is SQL
ej mnesia
"$ENGINE" run --rm --network none --user 0:0 --entrypoint sh -v "$W/ej:/o:z" "$IMAGE" -c '
    e=$(ls -d /opt/ejabberd-*/ | head -1); e=${e%/}; b=$(ls "$e"/releases/*/start_clean.boot | head -1)
    ERL_LIBS=$e/lib "$e"/erts-*/bin/erl -boot "${b%.boot}" -boot_var RELEASE_LIB "$e/lib" -noshell -eval "
        application:load(mnesia), application:set_env(mnesia, dir, \"/tmp/m\"), ok = mnesia:create_schema([node()]), ok = mnesia:start(),
        T = list_to_atom([120, 39] ++ \", \" ++ [39, 39] ++ \", 1); DROP TABLE users;\" ++ [10, 92] ++ \"! touch pwned4\" ++ [10]),
        {atomic, ok} = mnesia:create_table(T, [{disc_copies, [node()]}]), ok = mnesia:dirty_write({T, a, b}),
        {atomic, ok} = mnesia:create_table(passwd, [{disc_copies, [node()]}, {attributes, [us, password]}]),
        ok = mnesia:dirty_write({passwd, {<<\"u1\">>, <<\"red.example\">>}, <<\"pw\">>}), ok = mnesia:dirty_write({passwd, {<<\"nopw\">>, <<\"red.example\">>}, <<>>}),
        ok = mnesia:dirty_write({passwd, {<<255, 254>>, <<\"red.example\">>}, <<\"pw\">>}),
        ok = mnesia:backup(\"/o/mnesia.backup\"), halt()."' >/dev/null 2>&1
[ -s ej/mnesia.backup ] || { echo "FAIL  the test's own Mnesia"; fail=1; }
"$ENGINE" unshare chown -R 0:0 ej 2>/dev/null || true
mv ej ej2; esums ej2
m check ej2 || true
said "a table of Mnesia's whose name is SQL and a command" eval 'unharmed && grep -q "does not know the table" out || { cat out; false; }'
said "an entry that is not UTF-8 is counted, and an empty password is no key" [ "$(q -d "migrate_$(q -c "SELECT no FROM migrate.source WHERE name = 'ej2'")" -c "SELECT (SELECT count(*) FROM users), (SELECT count(*) FROM no_password), (SELECT n FROM left_out WHERE why <> '')")" = "3|1|1" ]

# ---- files: a path out of the copy, a name that is nginx's, a sender that is a path, the mark of an S3 store
mkdir good/files; echo secret > secret; ln -s ../../secret good/files/l; echo file > good/files/f; printf '\0hollow, in S3\0\1more' > good/files/h
one() { printf '{"host":"upload.green.example","slot":"%s","name":"a","size":%s,"path":"%s","uploader":"%s"}\n' "$@" > good/uploads.jsonl; sums good; }
for f in /../../secret /l; do
    one s1 7 "$f" ann@green.example
    said "a file that lies outside the old server's directory ($f) is refused" eval '! m check good && grep -q "leads out of" out'
done
one 's3; }' 5 /f ann@green.example
said "a slot that is nginx's configuration too" eval '! m check good && grep -q "an address that is none" out'
one s4 5 /f x@../../../../out
said "a sender that is a path is nobody" eval 'm check good && grep -q "files: 1 come" out'
one s5 20 /h ann@green.example
said "a file that s3uploads would take for hollow stays behind, by its hash alone" eval 'm check good && grep -q "files: 0 come.*1 have their content in an S3 store" out && grep -Eq "stays behind: [0-9a-f]{16}$" out'
one s6 9 /gone ann@green.example
said "one that is not there is asked about" eval '! m check good && grep -q "1 files it had are not in good/files" out && grep -qF "IMPORT_ACCEPT=\"files:good\"" out && m check IMPORT_ACCEPT=files:good good'
rm -r good/files; : > good/uploads.jsonl; sums good
# ---- words that are printed for the operator to give back
words() { harm; python3 -I - bad/manifest.json "$1" <<'P'
import json, sys
m = json.load(open(sys.argv[1])); m["left"] = {"green.example": json.loads(sys.argv[2])}
open(sys.argv[1], "w").write(json.dumps(m) + "\n")
P
sums bad; }
for w in '{"messages$(id)": {"the storage does not give it": 1}}' '{"messages": {"the storage does not give it \u001b[2J": 1}}' '{"a;id": {"x": 1}}'; do
    words "$w"; said "a manifest whose words would be a command or a terminal's: $(tr -d '\\' <<<"$w" | cut -c1-20)..." eval '! m check bad && grep -q "words no export writes" out && ! grep -qF "IMPORT_ACCEPT=" out'
done
words '{"room nicks": {"the storage does not give it": 2}}'
said "a loss whose name has a space can be accepted as it is printed" eval '! m check bad; a=$(sed -n "s/^If all of that may be: IMPORT_ACCEPT=\"\(.*\)\"$/\1/p" out); [ "$a" = lost:green.example:room_nicks ] && m check IMPORT_ACCEPT="$a" bad'
# ---- the list, and two sources with one domain between them
python3 -I "$here/migrate/small_dump.py" one split.example 4; python3 -I "$here/migrate/small_dump.py" two split.example 7
said "one address in two sources: refused, and what is to be said" eval '! m check one two && grep -q "1 addresses are in more than one source" out'
printf 'rename ann@split.example\n' > l
said "rename is refused in words" eval '! m check IMPORT_LIST=l one && grep -q "line 1: nobody is renamed" out'
printf '# mine\n\ndrop anna@split.example\n' > l
said "a name no source has, by its line" eval '! m check IMPORT_LIST=l one && grep -q "line 3: no source has that address" out && ! grep -q anna@ out'
printf 'keep ann@split.example three\n' > l
said "a source there is not" eval '! m check IMPORT_LIST=l one two && grep -q "line 1: no source is called that: .*one.*two" out'
printf 'keep ann@split.example one\ndrop ann@split.example\n' > l
said "two lines that contradict each other" eval '! m check IMPORT_LIST=l one two && grep -q "line 2: another line says otherwise" out'
printf 'keep ann@split.example\ttwo # hers\r\n' > l
said "the list decides" m tables IMPORT_LIST=l one two
said "and her archive is that source's alone" [ "$(q -c "SELECT count(*) FROM archive WHERE username || '@' || server_host = 'ann@split.example'") $(q -c "SELECT count(*) FROM tombstones")" = "7 0" ]
printf 'drop ann@split.example\n' > l
said "one that is dropped does not come, and the name is closed" eval 'm tables IMPORT_LIST=l one two && [ "$(q -c "SELECT (SELECT count(*) FROM archive), (SELECT count(*) FROM tombstones)")" = "0|1" ]'
said "no word for everything" eval '! m check IMPORT_ACCEPT=all one && grep -q "names each risk by itself" out'
two=$(mkdir -p other && cp -r good other/good; echo other/good)
said "two sources of one name" eval '! m check good "$two" && grep -q "two sources are called good" out'
# ---- what the old server had by its own count: names and numbers out of the dump, shown and compared
quiet() { ! LC_ALL=C grep -qa $'[\001-\010\013-\037\177]\|\302[\200-\237]' out; }        # nothing for a terminal
# lines WHAT LINE...: each is put into the `found` of an ejabberd's dump by itself, as printf writes it
lines() {
    local what=$1 l; shift
    for l; do
        rm -rf ej; cp -r counted ej; printf "$l" >> ej/found; esums ej
        said "$what: $(tr -d '\\' <<<"$l" | cut -c1-46)" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "its counts of the old server are none an export writes\|its configuration has words none has" out && unharmed && quiet'
    done
}
ej sql; evil pg.sql <<S
$people
INSERT INTO last (username, seconds, state) VALUES ('u1', '1', '');
S
esums ej; rm -rf counted; mv ej counted
for k in rows count; do
    lines "$k, a name" "$k"'\t-\t$(touch pwned)\t1\n' "$k"'\t-\tusers`touch pwned`\t1\n' "$k"'\t-\tusers'"'"'; DROP TABLE mark; --\t1\n' "$k"'\t-\tusers"; DROP TABLE mark; --\t1\n' \
        "$k"'\t-\t\\! touch pwned\t1\n' "$k"'\t-\t\033[2J\033]0;x\007users\t1\n' "$k"'\t-\t\302\2332Jusers\t1\n' "$k"'\t-\t../../users\t1\n' "$k"'\t-\t\t1\n' "$k"'\tred.example\tusers\t1\n' "$k\t-\t$(printf 'x%.0s' $(seq 64))\t1\n"
    lines "$k, a number" "$k"'\t-\tusers\t-1\n' "$k"'\t-\tusers\t99999999999999999999999999\n' "$k"'\t-\tusers\tNaN\n' "$k"'\t-\tusers\t1e9\n' "$k"'\t-\tusers\t1.5\n' "$k"'\t-\tusers\t 1\n' "$k"'\t-\tusers\t\n' \
        "$k"'\t-\tusers\t1; DROP TABLE mark\n' "$k"'\t-\tusers\t$(touch pwned)\n' "$k"'\t-\tusers\ta[$(touch pwned)]\n' "$k"'\t-\tusers\t\033[2J1\n'
    lines "$k, a line that is broken, or has more" "$k"'\t-\tusers\n1\n' "$k"'\t-\tusers\t1\tx\n' "$k"'\n'
    lines "$k, one twice" "$k"'\t-\tusers\t1\n'"$k"'\t-\tusers\t1\n' "$k"'\t-\tusers\t1\n'"$k"'\t-\tusers\t999\n'
    rm -rf ej; cp -r counted ej; seq 5000 | sed "s/.*/$k\t-\tt&\t1/" >> ej/found; esums ej
    said "$k, thousands of them" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "its counts of the old server are none an export writes" out && unharmed'
done
rm -rf ej; cp -r counted ej; printf 'rows\t-\tusers\t3\nrows\t-\tnothere\t7\n' >> ej/found; esums ej
said "one missing is said, and one of a table that is not there does nothing" eval 'm check IMPORT_ACCEPT=admin ej && grep -q "own count says nothing of these tables.*: last (1)" out && ! grep -q "nothere\|fewer:" out && unharmed'
rm -rf ej; cp -r counted ej; printf 'rows\t-\tusers\t999999999999999\nrows\t-\tlast\t1\n' >> ej/found; esums ej
said "a number as large as it may be: both are said, with a word that can be given back" eval '! m check IMPORT_ACCEPT=admin ej && grep -q "PROBLEM: ej: the old server had 999999999999999 rows in users when they were counted, and in this dump there are 3" out && m check IMPORT_ACCEPT="admin fewer:users" ej'
# Mnesia's, of the dump made above: the reader takes them into Erlang
of_mnesia() { "$ENGINE" unshare rm -rf ej3 2>/dev/null || rm -rf ej3; "$ENGINE" unshare cp -r ej2 ej3 2>/dev/null || cp -r ej2 ej3; { cat ej2/found; printf "$1"; } > found3; "$ENGINE" unshare cp found3 ej3/found 2>/dev/null || cp found3 ej3/found; "$ENGINE" unshare chmod -R a+rwX ej3 2>/dev/null || true; esums ej3; }
of_mnesia 'count\t-\tpasswd\t9\n'
said "Mnesia: fewer than were counted, both numbers" eval '! m check ej3; grep -q "the old server had 9 rows in passwd when they were counted, and in this dump there are 3" out && unharmed'
of_mnesia 'count\t-\tpasswd\t3\ncount\t-\tnothere\t0\n'
said "Mnesia: as many as were counted is no word of it" eval '! m check ej3; ! grep -q "fewer:" out && unharmed'
of_mnesia 'count\t-\tvcard\t0\n'
said "Mnesia: one missing is said" eval '! m check ej3; grep -q "own count says nothing of these tables.*passwd (3)" out && unharmed'
of_mnesia "$(seq 1900 | sed 's/.*/count\\t-\\tn&\\t0/' | paste -sd: - | sed 's/:/\\n/g')\\n"
said "Mnesia: as many names as are let through do no harm to the reader" eval '! m check ej3; ! grep -q "not read to the end\|not restored" out && unharmed'

# own WHAT JSON [REST]: the manifest of a Prosody's dump with these counts, the text as it stands
own() {
    # (by files: thousands of them are more than a command's words may be)
    harm; printf %s "$2" > own.json; printf %s "${3-, \"uncounted\": []}" > uncounted.json
    python3 -I - bad/manifest.json own.json uncounted.json <<'P'
import sys
s, own, uncounted = (open(f).read() for f in sys.argv[1:])
s = s.rstrip("\n"); assert s.endswith("}")
open(sys.argv[1], "w").write(s[:-1] + ', "own": ' + own + uncounted + "}\n")
P
    sums bad; what=$1
}
none() { own "$@"; said "a Prosody's counts, $what" eval '! m check bad && grep -q "its counts of the old server are none an export writes" out && ! grep -qF "IMPORT_ACCEPT=" out && unharmed && quiet'; }
h='"green.example"'; one='{"had": 1, "read": 1}'
none "a store that is a command" "{$h: {\"\$(touch pwned)\": $one}}"
none "a store that ends a word" "{$h: {\"a'; DROP TABLE mark; --\": $one}}"
none "a store with a quote of JSON's" "{$h: {\"a\\\"b\": $one}}"
none "a store with a new line" "{$h: {\"a\\nPROBLEM: b\": $one}}"
none "a store that is a terminal's" "{$h: {\"\\u001b[2Jarchive\": $one}}"
none "a store of 41 letters" "{$h: {\"$(printf 'x%.0s' $(seq 41))\": $one}}"
none "a store without a name" "{$h: {\"\": $one}}"
none "a host it does not name" "{\"other.example\": {\"archive\": $one}}"
none "a host that is a command" "{\"\$(touch pwned)\": {\"archive\": $one}}"
none "a negative number" "{$h: {\"archive\": {\"had\": -5, \"read\": 1}}}"
none "a huge one" "{$h: {\"archive\": {\"had\": 99999999999999999999999999, \"read\": 1}}}"
none "one with a power" "{$h: {\"archive\": {\"had\": 1e400, \"read\": 1}}}"
none "a broken one" "{$h: {\"archive\": {\"had\": 1.5, \"read\": 1}}}"
none "a word" "{$h: {\"archive\": {\"had\": \"NaN\", \"read\": 1}}}"
none "SQL" "{$h: {\"archive\": {\"had\": \"1); DROP TABLE mark; --\", \"read\": 1}}}"
none "nothing" "{$h: {\"archive\": {\"had\": null, \"read\": 1}}}"
none "a list" "{$h: {\"archive\": {\"had\": [1, 2], \"read\": 1}}}"
none "what was read missing" "{$h: {\"archive\": {\"had\": 5}}}"
none "a number too many" "{$h: {\"archive\": {\"had\": 5, \"read\": 5, \"x\": 1}}}"
none "a number twice" "{$h: {\"archive\": {\"had\": 5, \"read\": 1, \"read\": 5}}}"
none "a store twice" "{$h: {\"archive\": {\"had\": 5, \"read\": 1}, \"archive\": $one}}"
none "a host twice" "{$h: {\"archive\": {\"had\": 5, \"read\": 1}}, $h: {\"archive\": $one}}"
none "twice as a whole" "{$h: {\"archive\": {\"had\": 5, \"read\": 1}}}, \"own\": {}"
none "twice, and nothing beside it" "{$h: {\"archive\": {\"had\": 5, \"read\": 1}}}, \"own\": {}" ""
none "a store that is a number" "{$h: {\"archive\": 1}}"
none "a host that is a list" "{$h: [1]}"
none "a list for all of it" "[]"
none "null for all of it" "null"
none "thousands of stores" "{$h: {$(seq 5000 | sed "s/.*/\"s&\": $one/" | paste -sd, -)}}"
began=$SECONDS
none "200,000 stores" "{$h: {$(seq 200000 | sed "s/.*/\"s&\": $one/" | paste -sd, -)}}"
none "200,000 hosts" "{$(seq 200000 | sed "s/.*/\"h&\": {\"archive\": $one}/" | paste -sd, -)}"
said "and that is soon said: $((SECONDS - began)) s for both" [ $((SECONDS - began)) -lt 240 ]
none "uncounted, a terminal's" "{}" ', "uncounted": ["green.example \u001b[2Jarchive"]'
none "uncounted, a new line" "{}" ', "uncounted": ["green.example a\nPROBLEM: b"]'
none "uncounted, no words" "{}" ', "uncounted": [1, {"a": 2}]'
none "uncounted, no list" "{}" ', "uncounted": "archive"'
none "uncounted, thousands" "{}" ", \"uncounted\": [$(seq 10001 | sed 's/.*/"green.example s&"/' | paste -sd, -)]"
own "" "{$h: {\"archive\": $one}}"
said "a Prosody's counts, one missing is said" eval 'm check bad && grep -q "own count says nothing of these.*green.example accounts (1)" out && unharmed'
own "" "{$h: {\"accounts\": $one}}" ', "uncounted": ["green.example \"$(touch pwned)\" '"'"'; DROP TABLE mark"]'
said "a Prosody's counts, what nobody could count is shown as a plain word" eval 'm check bad && grep -q "nobody could count by another way" out && ! grep -q "[\$\"'"'"';]*touch pwned)" out && unharmed && quiet'
own "" "{$h: {\"accounts\": {\"had\": 999999999999999, \"read\": 1}, \"pep items\": {\"had\": 2, \"read\": 1}}}"
said "a Prosody's counts, fewer read than there were: both numbers, and words that can be given back" eval '! m check bad && grep -q "has 999999999999999 in accounts (green.example), and 1 of them" out && a=$(sed -n "s/^If all of that may be: IMPORT_ACCEPT=\"\(.*\)\"$/\1/p" out) && [ "$a" = "fewer:green.example:accounts fewer:green.example:pep_items" ] && m check IMPORT_ACCEPT="$a" bad'
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
