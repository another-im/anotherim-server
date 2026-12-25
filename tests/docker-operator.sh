#!/usr/bin/env bash
# README's commands on a machine with Docker, as an operator types them, with
# every port published, all parts on, and a restart of the machine. Run by
# tests/docker.sh operator, which restarts the machine between the two halves;
# it wants a machine of its own, and sudo.
#
#   tests/docker-operator.sh [ejabberd|prosody|openfire] first|after
#
# first: make env, dns, certs-selfsigned, up, the administrator, status, with
# MUX=1 TACKYGRAM=1 WEB=1; how long make up took and what the containers'
# memory is; from another host (a network namespace with an address of its
# own) every published TCP port answers and those of the loopback do not; the
# server sees that host's real IPv4 address; two people's day; then the
# backup by the very lines of docs/update-backup.md.
# after: with nobody touching anything the parts are connected, and the
# accounts, the messages, the room and the upload are there; the containers'
# logs, how large; then the backup's database and uploads restored, by the
# same page's lines, over a deployment that has lost them; then the
# daemon.json of docs/install.md in place: the same from outside, IPv6 too.
# IMAGE, APUSHD_IMAGE, MUX_IMAGE, TACKYGRAM_IMAGE, WEB_IMAGE: the images.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd} half=${2:-first}
D=operator-$SERVER.test IP=203.0.113.7 AWAY=203.0.113.50 IP6=2001:db8:7::7 AWAY6=2001:db8:7::50
PEER=8.8.8.8    # the other end of a call, on that same network of this machine alone: eturnal relays to no address for documentation
state=$root/state/$D
cd "$root"
P=anotherim-operator-$SERVER-test
dc() { "$ENGINE" compose --env-file "state/$D/compose.env" "$@"; }
id() { dc ps -aq "$1"; }
client() { xmpp_client "container:$(id "$SERVER")" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
connected() { [ "$(links "$(id "$SERVER")")" = 3 ]; }
uploads=http://localhost:5445
put=(upload localhost 5223 ann@$D secret-ann upload.$D $uploads)
[ "$SERVER" != openfire ] || put=(upload1 localhost 5223 ann@$D secret-ann httpfileupload.$D $uploads)
register() {
    case $SERVER in
        ejabberd) dc exec -T ejabberd ejabberdctl register "$1" $D "secret-$1" ;;
        prosody) dc exec -T prosody prosodyctl register "$1" $D "secret-$1" ;;
        openfire) dc exec -T openfire openfirectl register "$1" "secret-$1" ;;
    esac >/dev/null 2>&1 </dev/null
}
kept() {    # kept LABEL: what the two people have is there
    out=$(c recv ann@$D secret-ann 1; c mammuc bob@$D secret-bob room@conference.$D bob; c roster ann@$D secret-ann
          client fetch "$(cat "state/$D/upload.url")" "$uploads" 2>&1 || true)
    check "$1: the message, the room's history, the contact and the uploaded file are there" \
        eval 'matches "^archived bob@.*the first day" && matches "^archived room@.*hello room" && matches "^contact bob@$D Bob" && matches "^fetch: 200"' 
    [ "$fail" = 0 ] || sed 's/^/      /' <<<"$out"
}
# doc HEADING: the first block of commands under it in docs/update-backup.md
doc() { awk -v h="$1" '$0 == h {on = 1; next} on && /^```sh/ {in_ = 1; next} in_ && /^```/ {exit} in_' docs/update-backup.md; }
# lines BLOCK [B]: the page's head and BLOCK in a shell of their own
lines() {
    { doc "# Updating and backing up" | sed "s/^D=.*/D=$D/"; [ -z "${2:-}" ] || echo "B=$2"
      doc "$1" | if [ -n "${2:-}" ]; then grep -v '^B='; else cat; fi; } > "state/$D/lines.sh"
    ENGINE=$ENGINE bash "state/$D/lines.sh" </dev/null 2>&1
}
# proxies: Docker's own process for each published port, and what they take
proxies() {
    local p; p=$(pgrep -x docker-proxy || true)
    echo "      docker-proxy: $(grep -c . <<<"$p" || true) processes, $([ -z "$p" ] || as_root cat $(printf '/proc/%s/smaps_rollup ' $p) 2>/dev/null | awk '/^Pss:/ {s += $2} END {printf "%d", s / 1024}' || true) MB; the machine: $(free -m | awk '/^Mem/ {print $7 " of " $2}') MB available"
}
# another host, on a network the machine has $IP and $IP6 in
away() {
    ip link show wan >/dev/null 2>&1 || as_root sh -euc "ip netns add away; ip link add wan type veth peer name eth0 netns away
        ip addr add $IP/24 dev wan; ip addr add $IP6/64 dev wan nodad; ip link set wan up
        ip route add $PEER/32 dev wan; ip -n away addr add $PEER/32 dev eth0
        ip -n away addr add $AWAY/24 dev eth0; ip -n away addr add $AWAY6/64 dev eth0 nodad; ip -n away link set eth0 up"
}
open_() { as_root ip netns exec away timeout 4 bash -c "exec 3<>/dev/tcp/${2:-$IP}/$1" 2>/dev/null; }
from_outside() {
    local p shut ports="5222 5223 5269 5443 3478 7881 5349 5444"
    away
    [ $SERVER = openfire ] || ports="$ports 7777"
    shut=$(for p in $ports; do open_ $p || echo $p; done | xargs)
    check "from another host every published TCP port answers ($ports)${shut:+; not: $shut}" [ -z "$shut" ]
    shut=$(for p in 5445 5446 7880 5280 5347 5432; do ! open_ $p || echo $p; done | xargs)
    check "and those for the host's proxy, the component ports and the database do not${shut:+; open: $shut}" [ -z "$shut" ]
    shut=$(for p in 5445 5446 7880; do timeout 4 bash -c "exec 3<>/dev/tcp/127.0.0.1/$p" 2>/dev/null || echo $p; done | xargs)
    # a call's way as a phone takes it: TURN and a datagram through its relay
    out=$(as_root ip netns exec away python3 "$here/xmpp-client.py" turn $IP 5223 ann@$D secret-ann $IP $PEER 2>&1 || true)
    check "and from there TURN gives a relay that carries, by udp and tcp" has "udp relay: comes through" "tcp relay: comes through"
    has "udp relay: comes through" || tail -5 <<<"$out" | sed 's/^/      /'
    check "which answer on this host's loopback${shut:+; not: $shut}" [ -z "$shut" ]
}
# seen ADDRESS: ejabberd's log names it as a client's
seen() { dc logs --no-log-prefix ejabberd 2>&1 | grep -F "Accepted connection [" | grep -F "$1]:" >/dev/null; }
finish() { [ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"; exit $fail; }

if [ "$half" = first ]; then
    [ ! -f "$state/compose.env" ] || { dc down -v >/dev/null 2>&1; as_root rm -rf "$state"; }
    COMPOSE_PROJECT_NAME=$P; project_free; unset COMPOSE_PROJECT_NAME
    more=(); [ $SERVER = ejabberd ] || more+=(SERVER=$SERVER)
    make -s env DOMAIN=$D IP=$IP MUX=1 TACKYGRAM=1 TG_API_ID=1 TG_API_HASH=x WEB=1 "${more[@]}" 2>&1 | sed 's/^/      /'
    make -s dns DOMAIN=$D IP=$IP >/dev/null
    make -s certs-selfsigned DOMAIN=$D >/dev/null
    for i in $(dc config --images); do "$ENGINE" image inspect "$i" >/dev/null 2>&1 || "$ENGINE" pull -q "$i" >/dev/null; done
    t=$SECONDS
    check "make up" eval 'make -s up DOMAIN=$D >"state/$D/up.log" 2>&1'
    echo "      make up took $((SECONDS - t)) s, the images being there"
    check "the push service, MUX and the Telegram gateway are connected ($((SECONDS - t)) s after make up began)" wait_for 180 connected
    if [ $SERVER = openfire ]; then     # there from the first start (docs/openfire.md)
        admin() { out=$(c mechs admin@$D "$(sed -n 's/^ADMIN_PASSWORD=//p' "state/$D/openfire.env")" SCRAM-SHA-256); has "sasl SCRAM-SHA-256: accepted"; }
        check "the administrator logs in with the password of openfire.env" wait_for 90 admin
    else
        check "the administrator is made" wait_for 90 register admin
    fi
    register ann; register bob
    check "no container's log grows without a bound" \
        eval '[ "$("$ENGINE" inspect -f "{{.HostConfig.LogConfig.Type}}" $(dc ps -aq) | sort -u)" = local ]'
    check "make status" eval 'make -s status DOMAIN=$D >/dev/null 2>&1 </dev/null'
    "$ENGINE" stats --no-stream --format '{{.Name}} {{.MemUsage}}' | sed 's/^/      /'
    proxies
    from_outside
    if [ $SERVER = ejabberd ]; then
        check "ejabberd sees that host's own IPv4 address" \
            wait_for 5 seen "::ffff:$AWAY"
    fi

    c roster ann@$D secret-ann bob@$D Bob >/dev/null
    c send bob@$D secret-bob ann@$D "the first day" >/dev/null
    if [ $SERVER = openfire ]; then c ownroom ann@$D secret-ann room@conference.$D ann "hello room" >/dev/null
    else c groupchat ann@$D secret-ann room@conference.$D ann "hello room" >/dev/null; fi
    out=$(client "${put[@]}" 2>&1 || true)
    check "a file put and read back the same" eval 'matches "^put: 20[01]" && matches "^get.*: 200 same"'
    sed -n 's/^get \(https.*\)/\1/p' <<<"$out" > "state/$D/upload.url"
    kept "a person's day"
    out=$(lines "## Backup") || true
    grep -E ' files$|WHOLE|rror' <<<"$out" | sed 's/^/      /' || true
    check "the backup by the documentation's lines" matches "^THE BACKUP IS WHOLE"
    sed -n 's/^THE BACKUP IS WHOLE: //p' <<<"$out" > "$root/state/backup-$SERVER"
    check "and the deployment is up again" wait_for 180 connected
    finish
fi

up=$(cut -d. -f1 /proc/uptime)
check "the machine restarted ($up s ago), nobody touching anything: the three parts are connected" wait_for 240 connected
echo "      connected $(cut -d. -f1 /proc/uptime) s after the start of the machine"
dc ps -a --format '{{.Service}} {{.Status}}' | sed 's/^/      /'
kept "after the restart"
B=$(cat "$root/state/backup-$SERVER")
# lost: the archive and the uploads
v=uploads; case $SERVER in prosody | openfire) v=$SERVER ;; esac
case $SERVER in ejabberd) table=archive ;; prosody) table=prosody ;; openfire) table=ofMessageArchive ;; esac
dc exec -T postgres sh -c 'psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "DELETE FROM '$table'"' </dev/null || true
out=$(c recv ann@$D secret-ann 1)
check "(the archive emptied: the message is gone)" eval '! matches "^archived bob@.*the first day"'
out=$(lines "## Restoring the database" "$B") || true
check "the database restored by the documentation's lines" matches "^THE DATABASE IS RESTORED"
matches "^THE DATABASE IS RESTORED" || tail -15 <<<"$out"
out=$( { doc "# Updating and backing up" | sed "s/^D=.*/D=$D/"; echo "B=$B"; doc "## Restoring a volume" | sed "s/^v=.*/v=$v/"; } > "state/$D/lines.sh"; bash "state/$D/lines.sh" </dev/null 2>&1) || true
check "the volume $v by the same page's" matches "^$v IS RESTORED"
matches "^$v IS RESTORED" || tail -15 <<<"$out"
check "the parts are connected" wait_for 240 connected
kept "after the restore"

# the file docs/install.md gives for /etc/docker/daemon.json, by its own steps
sed -n '/^```json$/,/^```$/p' docs/install.md | grep -v '^```' > "state/$D/daemon.json"
as_root cp "state/$D/daemon.json" /etc/docker/daemon.json
as_root systemctl restart docker
make -s down DOMAIN=$D >/dev/null 2>&1
t=$SECONDS
check "with the documentation's daemon.json: make down, make up" eval 'make -s up DOMAIN=$D >"state/$D/up.log" 2>&1'
echo "      make up took $((SECONDS - t)) s"
check "the parts are connected" wait_for 240 connected
proxies
from_outside
if [ $SERVER = ejabberd ]; then
    open_ 5222 $IP6 || true
    check "ejabberd sees that host's own IPv6 address" wait_for 5 seen "$AWAY6"
    check "and its IPv4 address" wait_for 5 seen "::ffff:$AWAY"
fi
kept "with that file"
if [ "${KEEP:-0}" != 1 ]; then dc down -v >/dev/null 2>&1; as_root rm -rf "$state" "$B" "$root/state/backup-$SERVER"; as_root ip netns del away 2>/dev/null || true
    as_root rm -f /etc/docker/daemon.json; as_root systemctl restart docker; fi
finish
