#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Openfire's push plugin (openfire/modules/devicepush/) alone, on the image Ignite Realtime publishes of a released Openfire,
# with nothing else of ours.
#
#   JAR=<devicepush.jar> tests/devicepush.sh [hsqldb|postgresql|mysql|mariadb]...     without a name all four, one after another
#
# Checked on each database: installed by the console's upload on a running server, the version shown there; a phone as
# Conversations and Monal register it (no field of ours) is pushed for a message, an encrypted one and a call while it is
# signed out, while its session is held and while it is frozen; one of another.im's gets its summary
# sealed; the registrations are there after a restart; removed by the console it leaves nothing that answers, and the server
# works on; put into plugins/ by hand it is there again, with what was registered; and no error in the log all the while.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
JAR=${JAR:?JAR=<devicepush.jar>}
OPENFIRE_IMAGE=${OPENFIRE_IMAGE:-ghcr.io/igniterealtime/openfire:v5.1.2@sha256:5c9119cd4ea6edaa4dfead0cccbeb98847614d47d61715de8fd98c3b189670d6}
if [ $# != 1 ]; then
    [ $# != 0 ] || set -- hsqldb postgresql mysql mariadb
    for db; do "$0" "$db" || fail=1; done
    exit $fail
fi
db=$1 D=stock.test
P=devicepush-$db${LANE:+-$LANE}
work=$(mktemp -d)
name=$(basename "$JAR" .jar)
e() { "$ENGINE" "$@"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $P $work"; return; fi
    e rm -fv -t 0 $P $P-db $P-apps $P-push >/dev/null 2>&1 || true
    e network rm $P >/dev/null 2>&1 || true
    e volume rm $P >/dev/null 2>&1 || true
    rm -rf "$work"
}
on_exit cleanup
e network create $P >/dev/null
driver='' url=''
case $db in
    hsqldb) ;;
    postgresql) driver=org.postgresql.Driver url=jdbc:postgresql://$P-db:5432/openfire
        e run -d --name $P-db --network $P --cpus 1 --memory 1g -e POSTGRES_USER=openfire -e POSTGRES_PASSWORD=pw "${POSTGRES_IMAGE:-docker.io/library/postgres:17-alpine}" >/dev/null ;;
    mysql) driver=com.mysql.cj.jdbc.Driver url="jdbc:mysql://$P-db:3306/openfire?rewriteBatchedStatements=true\&amp;characterEncoding=UTF-8\&amp;serverTimezone=UTC\&amp;allowPublicKeyRetrieval=true\&amp;useSSL=false"
        e run -d --name $P-db --network $P --cpus 1 --memory 1g -e MYSQL_DATABASE=openfire -e MYSQL_USER=openfire -e MYSQL_PASSWORD=pw -e MYSQL_ROOT_PASSWORD=pw "${MYSQL_IMAGE:-docker.io/library/mysql:8.0}" >/dev/null ;;
    mariadb) driver=org.mariadb.jdbc.Driver url="jdbc:mariadb://$P-db:3306/openfire?rewriteBatchedStatements=true"
        e run -d --name $P-db --network $P --cpus 1 --memory 1g -e MARIADB_DATABASE=openfire -e MARIADB_USER=openfire -e MARIADB_PASSWORD=pw -e MARIADB_ROOT_PASSWORD=pw "${MARIADB_IMAGE:-docker.io/library/mariadb:11.8}" >/dev/null ;;
    *) echo "usage: $0 [hsqldb|postgresql|mysql|mariadb]..." >&2; exit 2 ;;
esac
db_up() {   # over TCP: the start scripts of all three serve a socket first
    case $db in
        postgresql) e exec $P-db pg_isready -h $P-db -U openfire ;;
        mysql) e exec $P-db mysql -h $P-db -uopenfire -ppw -e 'SELECT 1' openfire ;;
        mariadb) e exec $P-db mariadb -h $P-db -uopenfire -ppw -e 'SELECT 1' openfire ;;
    esac >/dev/null 2>&1
}
provider=org.jivesoftware.database.DefaultConnectionProvider
if [ $db = hsqldb ]; then mode='<mode>embedded</mode>' provider=${provider/Default/Embedded}; else
    wait_for 120 db_up || { echo "FAIL  the database did not start"; exit 1; }
    mode="<mode>standard</mode><defaultProvider><driver>$driver</driver><serverURL>${url//\\/}</serverURL><username>openfire</username><password>pw</password><minConnections>5</minConnections><maxConnections>25</maxConnections><connectionTimeout>1.0</connectionTimeout></defaultProvider>"
fi
users='' n=0
for u in conv monal ours bob dora; do n=$((n + 1)); users="$users<user$n><username>$u</username><password>pw-$u</password></user$n>"; done
cat > "$work/openfire.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<jive>
  <adminConsole><port>9090</port><securePort>9091</securePort></adminConsole>
  <locale>en</locale>
  <connectionProvider><className>$provider</className></connectionProvider>
  <autosetup><run>true</run><locale>en</locale>
    <xmpp><domain>$D</domain><fqdn>$D</fqdn><auth><anonymous>false</anonymous></auth><socket><ssl><active>true</active></ssl></socket></xmpp>
    <database>$mode</database>
    <admin><email>admin@example.com</email><password>admin</password></admin>
    <authprovider><mode>default</mode></authprovider>
    <users>$users</users>
  </autosetup>
</jive>
EOF
chmod 0755 "$work"; chmod 0644 "$work/openfire.xml"; cp "$JAR" "$work/$name.jar"; chmod 0644 "$work/$name.jar"
e volume create $P >/dev/null
e run -d --name $P --network $P --network-alias $D --cpus 2 --memory 2g --log-driver $RIG_LOG -v $P:/var/lib/openfire \
    -v "$work/openfire.xml:/usr/local/openfire/conf_org/openfire.xml:ro,z" "$OPENFIRE_IMAGE" >/dev/null
py() { e run --rm --network $P -v "$here/devicepush.py:/d.py:ro,z" -v "$work:/w:ro,z" "$PYTHON_IMAGE" python3 /d.py "$@"; }
c() { xmpp_client $P "$1" $P 5223 "${@:2}" 2>&1 || true; }
up() { [[ "$(c features bob@$D pw-bob $D)" == *"done result"* ]]; }
olog() { e exec $P sh -c 'cat /var/log/openfire/openfire.log'; }
said() { olog | grep -c -- "$1" || true; }
more() { [ "$(said "$1")" -gt "$2" ]; }
wait_for 60 up || { echo "FAIL  the server did not start"; e logs --tail 30 $P; exit 1; }
echo "      $db: $OPENFIRE_IMAGE, $name.jar"
# a dead connection is noticed soon, and an App Server that says nothing stays
py property $P xmpp.client.idle=20000 xmpp.client.idle.ping=false xmpp.component.idle=-1 xmpp.component.defaultSecret=s3 xmpp.component.permission=blacklist \
    xmpp.component.socket.active=true route.all-resources=true stream.management.requestFrequency=1
errors() { olog | grep -E ' (ERROR|FATAL) |Exception' || true; }
before=$(errors | wc -l)

on=$(said 'Push is on'); out=$(py upload $P "/w/$name.jar" 2>&1 || true)
check "$db: the console takes the jar while the server runs" grep -q 'uploadsuccess=true' <<<"$out"
check "$db: push is on" wait_for 40 more 'Push is on' "$on"
out=$(py plugins $P); check "$db: the console shows its version" grep -qE 'Device Push.*\| [0-9]+\.[1-9][0-9]*\.[0-9]+' <<<"$out"
features() { out=$(c features conv@$D pw-conv conv@$D); }
features; check "$db: an account says that it does XEP-0357" grep -qx 'feature urn:xmpp:push:0' <<<"$out"

servers() {
    e rm -fv -t 0 $P-apps $P-push >/dev/null 2>&1 || true
    for s in apps push; do e run -d --name $P-$s --network $P --log-driver $RIG_LOG --cpus 0.2 --memory 128m -v "$here/devicepush.py:/d.py:ro,z" "$PYTHON_IMAGE" python3 -u /d.py server $P 5275 s3 $s.$D >/dev/null; done
}
there() { [ "$(e logs $P-apps 2>&1 | grep -c '^connected')" = 1 ] && [ "$(e logs $P-push 2>&1 | grep -c '^connected')" = 1 ]; }
servers; check "$db: the App Servers are connected" wait_for 30 there
got() { for s in apps push; do e logs $P-$s 2>&1; done | grep "^pub $1 " || true; }
count() { got "$1" | wc -l; }
rung() { [ "$(count "$1")" -gt "$2" ]; }
# rings WHAT NODE COMMAND...: what the command brings is pushed to the node; $new, the publishes
rings() {
    local what=$1 node=$2 n; shift 2; n=$(count "$node"); "$@" >/dev/null
    check "$db: $what" wait_for 6 rung "$node" "$n"; sleep 1; new=$(got "$node" | tail -n +$((n + 1)))
}
send() { c fsend bob@$D pw-bob "$1@$D" "$2"; }
three() {   # three ACCOUNT NODE HOW
    rings "$1, $3: a message rings" "$2" send "$1" message
    check "$db: $1, $3: it is told that there is one, not what nor from whom" eval 'grep -q "last-message-body=New_Message" <<<"$new" && ! grep -q "hello\|bob" <<<"$new"'
    rings "$1, $3: an encrypted message rings" "$2" send "$1" omemo2body
    rings "$1, $3: a call rings" "$2" send "$1" propose
}
enable() { c fenable "$1@$D" "pw-$1" "$2.$D" "$3" "${@:4}"; }
refresh() { out=$(enable "$1" apps "tok-$1" "$2" "${@:3}"); check "$db: $1 enables push ($2)" grep -q '^push: result' <<<"$out"; }
# Conversations: a node and a secret; Monal: its module too
for how in offline hibernate; do
    refresh conv $how secret=abc; three conv tok-conv $how
    refresh monal $how pushModule=monalProdiOS secret=abc; three monal tok-monal $how
done
# the socket stays, nothing is read: a phone frozen by its system is rung in seconds; where Openfire does not ask for each
# acknowledgement (its default), once the server gives the connection up
frozen() { c fenable conv@$D pw-conv apps.$D tok-conv frozen:$1 secret=abc > "$work/frozen" & frozen=$!; wait_for 20 grep -q '^frozen' "$work/frozen"; n=$(count tok-conv); send conv message >/dev/null; }
frozen 15; check "$db: conv, frozen: a message rings in seconds" wait_for 12 rung tok-conv "$n"; wait $frozen || true
py property $P stream.management.requestFrequency=5
frozen 40; check "$db: conv, frozen, with Openfire's own setting: it is woken once its connection ends" wait_for 40 rung tok-conv "$n"; wait $frozen || true
py property $P stream.management.requestFrequency=1
KEY=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
out=$(enable ours push tok-ours offline pushModule=demo apushEncryptionPublicKey=$KEY apushCalls=also)
check "$db: another.im's app enables push" grep -q '^push: result' <<<"$out"
rings "another.im's app: a message rings" tok-ours send ours message
check "$db: sealed: nothing of it to be read" eval 'grep -q "apushEncrypted=" <<<"$new" && grep -q "last-message-body=New_message" <<<"$new" && ! grep -q "hello\|bob" <<<"$new"'
rings "another.im's app: a call rings" tok-ours send ours propose

e restart -t 60 $P >/dev/null; wait_for 90 up || true
servers; check "$db: after a restart the App Servers are connected" wait_for 60 there
rings "after a restart a message rings, with no new enable" tok-monal send monal message

out=$(py delete $P "$name" 2>&1 || true); gone() { ! e exec $P test -e "/var/lib/openfire/plugins/$name"; }
check "$db: the console removes it" wait_for 40 gone
sleep 3; features; check "$db: nothing answers for push any more" eval 'grep -q "^done result" <<<"$out" && ! grep -q "push:0\|ns.another.im" <<<"$out"'
threads() { e exec $P sh -c 'for t in /proc/[0-9]*/task/*/comm; do cat $t 2>/dev/null; done' | grep -c "^$name" || true; }
check "$db: none of its threads is left" [ "$(threads)" = 0 ]
n=$(count tok-monal); out=$(send monal message); check "$db: a message is taken as before" grep -q '^sent' <<<"$out"
sleep 3; check "$db: and pushed to nobody" [ "$(count tok-monal)" = "$n" ]
on=$(said 'Push is on'); e cp "$work/$name.jar" "$P:/var/lib/openfire/plugins/$name.jar"
check "$db: put into plugins/ by hand it is on again" wait_for 60 more 'Push is on' "$on"
check "$db: with its threads" [ "$(threads)" -ge 1 ]
rings "and what was registered rings" tok-monal send monal message
check "$db: no error in the log" [ "$(errors | wc -l)" = "$before" ]
[ "$(errors | wc -l)" = "$before" ] || errors | tail -n +$((before + 1)) | head -20 | cut -c1-300 | sed 's/^/      /'
echo "      it says at the start:"; olog | grep -E 'devicepush|DevicePush|Advice' | grep -v ERROR | cut -c1-260 | sort -u -k4 | head -12 | sed 's/^/      /'
[ "$fail" = 0 ] && echo "devicepush $db: ok" || echo "devicepush $db: FAILED"
exit $fail
