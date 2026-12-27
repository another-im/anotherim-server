#!/usr/bin/env bash
# Who may register, live, as people from different places meet it: every way
# of REGISTRATION and REGISTRATION_VIA, whose address counts as the operator's
# network, guests on and off, and make check's word on it.
#
#   tests/registration.sh [ejabberd|prosody|openfire]
#
# IMAGE, APUSHD_IMAGE, and MUX_IMAGE for the guests (without it they are left out).
#
# With Docker it wants a machine of its own and sudo (tests/docker.sh run
# tests/registration.sh ejabberd): the ports are published as they are, and
# another host stands beside the machine, a network namespace `away` with an
# address in the operator's network and one in the world, of IPv4 and IPv6.
# With rootless Podman there is this host alone, on its loopback, and what is
# shown is that nobody counts as from the network: make env refuses `lan`
# there, so the line is put into settings.env by hand.
#
# REGISTRATION_LAN is as wide as somebody careless writes it: all private
# addresses, those the engine gives its networks among them. Whom the server
# sees behind each connection is read in its container and printed.
# KEEP=1 leaves the project. ~8 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
: "${IMAGE:?IMAGE=<the $SERVER image>}" "${APUSHD_IMAGE:?}"
SERVER_IMAGE=$IMAGE; unset IMAGE    # (compose would take it before compose.env's)
project anotherim-registration-$SERVER
project_free
DOMAIN=registration-$SERVER.test
state=$root/state/$DOMAIN
work=$(mktemp -d)
LAN4=192.168.77.50 LAN6=fd77::50 WORLD4=203.0.113.50 WORLD6=2001:db8:7::50     # the other host's
HERE_LAN4=192.168.77.1 HERE_LAN6=fd77::1 IP=203.0.113.7 IP6=2001:db8:7::7      # this machine's
WIDE="192.168.0.0/16 172.16.0.0/12 10.0.0.0/8 fc00::/7"
rootless=; [ "${ENGINE##*/}" != podman ] || rootless=1
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN ENGINE="$ENGINE"; }
menv() { mk env IP=$IP SERVER=$SERVER IMAGE="$SERVER_IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" ${MUX_IMAGE:+MUX_IMAGE="$MUX_IMAGE"} CAPTCHA_DIFFICULTY=2 "$@" 2>&1; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    [ -n "$rootless" ] || as_root sh -c 'ip link del wan; ip netns del away' 2>/dev/null || true
    [ -z "${daemon:-}" ] || { as_root rm -f /etc/docker/daemon.json; as_root systemctl restart docker; }
    wipe; rm -r -- "$work"
}
on_exit cleanup
wipe
if [ -n "$rootless" ]; then
    case $SERVER in ejabberd) port=9223 ;; prosody) port=16223 ;; openfire) port=31223 ;; esac
    ws_port=$((port + 220))
else
    port=5223 ws_port=5443
    as_root sh -euc "ip netns add away; ip link add wan type veth peer name eth0 netns away
        ip addr add $HERE_LAN4/24 dev wan; ip addr add $HERE_LAN6/64 dev wan nodad; ip addr add $IP/24 dev wan; ip addr add $IP6/64 dev wan nodad
        ip link set wan up
        ip -n away addr add $LAN4/24 dev eth0; ip -n away addr add $LAN6/64 dev eth0 nodad
        ip -n away addr add $WORLD4/24 dev eth0; ip -n away addr add $WORLD6/64 dev eth0 nodad; ip -n away link set eth0 up"
fi
case $SERVER in openfire) ws_path=/ws/ ;; *) ws_path=/websocket ;; esac

rig() {     # the compose files: make env's, and this rig's own
    { echo "services:"
      echo "  $SERVER:"
      echo "    logging: {driver: $RIG_LOG}"
      [ -z "$rootless" ] || echo "    ports: !override [\"127.0.0.1:$port:5223\", \"127.0.0.1:$ws_port:5443\"]"
      [ -z "$rootless" ] || [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
      echo "  postgres: {command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"; } > "$state/rig.yaml"
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml$([ -z "$rootless" ] || echo ":$(tests/noports.sh "$state")")
}
id() { compose ps -q $SERVER; }
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
answers() { from host ask "$DOMAIN" >/dev/null 2>&1; }
start() {   # what make env wrote, running
    rig; mk up > "$work/up" 2>&1 || { tail -20 "$work/up"; exit 1; }
    wait_for 240 up || { compose logs --tail 40 $SERVER; exit 1; }
    wait_for 60 answers || true
}
now() {     # now SETTING...: make env with them, and up
    echo "--- $*"
    out=$(menv "$@") || { sed 's/^/      /' <<<"$out"; check "make env takes $*" false; return 0; }
    [ -f "$state/certs/server.pem" ] || mk certs-selfsigned >/dev/null
    [ ! -f "$work/lines" ] || cat "$work/lines" >> "$state/settings.env"
    start
}
# from WHERE COMMAND ARG...: tests/registration/client.py from there; its HOST is this machine as that place reaches it
from() {
    local where=$1 cmd=$2 to=; shift 2
    case $where in
        host) to=$([ -n "$rootless" ] && echo 127.0.0.1 || echo $IP) ;;
        lan4) to=$HERE_LAN4 ;; lan6) to=$HERE_LAN6 ;; world4) to=$IP ;; world6) to=$IP6 ;;
        box)    # somebody in a container on another of the engine's networks
            "$ENGINE" run --rm -v "$here:/t:ro,z" -e C=/t/xmpp-client.py "$PYTHON_IMAGE" python3 -u /t/registration/client.py $cmd $HERE_LAN4 "$@" 2>&1; return ;;
    esac
    if [ $where != host ]; then as_root ip netns exec away env C="$here/xmpp-client.py" python3 -B "$here/registration/client.py" $cmd $to "$@" 2>&1
    else C="$here/xmpp-client.py" PORT=$port WS_PORT=$ws_port python3 -B "$here/registration/client.py" $cmd $to "$@" 2>&1; fi
}
register() {    # register WHERE NAME [TOKEN]: an account made from there
    local where=$1 to=127.0.0.1 run=(); shift
    case $where in lan4) to=$HERE_LAN4 ;; world4) to=$IP ;; esac
    [ $where = host ] || run=(as_root ip netns exec away)
    ${run[@]+"${run[@]}"} python3 -B "$here/xmpp-client.py" register $to $port $DOMAIN "$1" "secret-$1" ${2:+"$2"} 2>&1 | tail -1
}
seen() {    # seen WHERE: the address the server sees behind a connection from there
    local pid; from $1 hold "$DOMAIN" 6 > "$work/hold" & pid=$!
    wait_for 10 grep -q ready "$work/hold" || true
    { "$ENGINE" exec "$(id)" cat /proc/net/tcp /proc/net/tcp6 2>/dev/null || true; } | python3 -c '
import ipaddress, struct, sys
got = set()
for l in sys.stdin:
    f = l.split()
    if len(f) < 4 or f[3] != "01" or not f[1].endswith(":1467"): continue      # established, to 5223
    h = f[2].split(":")[0]
    a = ipaddress.ip_address(b"".join(struct.pack("<I", int(h[i:i + 8], 16)) for i in range(0, len(h), 8)))
    got.add(str(getattr(a, "ipv4_mapped", None) or a))
print(" ".join(sorted(got)) or "nothing")'
    wait $pid || true
}
# offered WHERE WANT: the form somebody from there gets begins with WANT
offered() {
    local out; out=$(from $1 ask "$DOMAIN" || true)
    check "$1: ${3:-}$(sed -n 's/^form: //p' <<<"$out" | cut -c1-110)" grep -q "^form: $2" <<<"$out"
    grep -q "^form" <<<"$out" || tail -3 <<<"$out" | sed 's/^/      /'
}
made() { local got; got=$(register "${@:2}"); check "$1 ($got)" grep -q "^register $3: result" <<<"$got"; }
# not_made TITLE WHY WHERE NAME [TOKEN]: refused, with WHY in the answer
not_made() { local got why=$2; got=$(register "${@:3}"); check "$1 ($got)" eval '[[ $got = register* && $got != *": result"* && $got = *$why* ]]'; }
stranger=$([ -n "$rootless" ] && echo host || echo world4)
places=$([ -n "$rootless" ] && echo host || echo "lan4 world4 host box")
code() { invite_line $DOMAIN || { echo "FAIL  no invitation from invite.sh"; fail=1; token=none; }; }
judged() {  # make check asks through port 5223 of IP, as this host reaches it
    [ -z "$rootless" ] || return 0
    out=$(mk check IP=$IP 2>&1 || true)
    check "make check: $(grep 'REGISTRATION=' <<<"$out" | tr -s ' ' | cut -c1-150)" grep -q "^ok .*REGISTRATION=.*$1" <<<"$out"
}
may_invite() { { xmpp_client "container:$(id)" cinvite localhost 5223 ann@$DOMAIN secret-ann 2>&1 || true; } | tail -1; }
anon() { { xmpp_client "container:$(id)" anon localhost 5223 $DOMAIN $1 2>&1 || true; } | tail -1; }

now REGISTRATION_INTERVAL=infinity
check "a new deployment: restricted, by invitation" eval 'grep -qx REGISTRATION=restricted "$state/settings.env" && grep -qx REGISTRATION_VIA=invite "$state/settings.env"'
for w in $places; do offered $w "refused not-allowed"; done
code; made "with an invitation of the operator's" $stranger ivy "$token"
not_made "  and not twice with one" "" $stranger ivo "$token"
judged "nobody else is let in"
# the administrator, as setup.sh makes it: on Prosody a role, elsewhere the name
case $SERVER in
    ejabberd) for n in ann admin; do compose exec -T ejabberd ejabberdctl register $n $DOMAIN secret-$n </dev/null; done ;;
    prosody) compose exec -T prosody prosodyctl register ann $DOMAIN secret-ann </dev/null
        compose exec -T prosody prosodyctl shell "user:create('admin@$DOMAIN', 'secret-admin', 'prosody:admin')" </dev/null ;;
    openfire) compose exec -T openfire openfirectl register ann secret-ann </dev/null ;;
esac >/dev/null 2>&1 || true
now ENABLE_INVITES=1; got=$(may_invite); check "somebody with an account invites new ones ($got)" [ "$got" = "invite: account too" ]
now ENABLE_INVITES=0; got=$(may_invite); check "with 0 not ($got)" [ "$got" != "invite: account too" ]

echo "=== REGISTRATION_VIA=lan: who counts"
if [ -n "$rootless" ]; then
    check "make env refuses it with rootless Podman" \
        grep -q "does nothing with rootless Podman" <<<"$(menv REGISTRATION_VIA="invite captcha lan" REGISTRATION_LAN="$WIDE" || true)"
    printf '%s\n' "REGISTRATION_VIA=invite captcha lan" "REGISTRATION_LAN=$WIDE 127.0.0.0/8" "REGISTRATION_NOT_LAN=" > "$work/lines"
    now REGISTRATION_VIA="invite captcha"
    echo "      a client of this host is seen as $(seen host); the container's own networks: $("$ENGINE" exec "$(id)" own-networks.sh)"
    offered host proof "put into settings.env by hand, still "
    out=$(from host ws "$DOMAIN" $ws_path || true); check "over the WebSocket: $(tail -1 <<<"$out")" grep -q "^form: proof" <<<"$out"
    rm "$work/lines"
else
    now REGISTRATION_VIA="invite captcha lan" REGISTRATION_LAN="$WIDE"
    echo "      the container's own networks: $("$ENGINE" exec "$(id)" own-networks.sh)"
    echo "      never: $(sed -n 's/^REGISTRATION_NOT_LAN=//p' "$state/settings.env")"
    for w in lan4 world4 lan6 world6 host box; do echo "      a client from $w is seen as $(seen $w)"; done
    offered lan4 plain; offered world4 proof; offered host proof; offered box proof
    offered world6 proof "IPv6 from the world: "; offered lan6 proof "IPv6, hidden by Docker: "
    out=$(from lan4 ws "$DOMAIN" $ws_path || true); check "lan4 over the WebSocket: $(tail -1 <<<"$out")" grep -q "^form: proof" <<<"$out"
    made "from the network, for a name and a password" lan4 lana
    made "from the world, with the proof" world4 wilma
    judged "the proof of work is asked"
    now REGISTRATION_INTERVAL=600
    made "one account an address in ten minutes, from the network too" lan4 lena
    not_made "  and not two" "resource-constraint" lan4 lora
    now REGISTRATION_VIA=lan REGISTRATION_INTERVAL=infinity
    offered lan4 plain; offered world4 "refused not-allowed"; offered host "refused not-allowed"
    code; not_made "an invitation does not count" "" world4 lutz "$token"
fi

echo "=== one account an address in a time, but for who has an administrator's invitation"
wait=90
now REGISTRATION_VIA="invite captcha" REGISTRATION_INTERVAL=$wait ENABLE_INVITES=1
invited_by() { token=$({ xmpp_client "container:$(id)" cinvite localhost 5223 $1@$DOMAIN secret-$1 2>&1 || true; } | sed -n 's/^token: //p'); [ -n "$token" ] || check "an invitation of $1's" false; }
code; made "invited by the operator" $stranger inga "$token"; used=$token
code; made "  and at once a second one, from the same address" $stranger igor "$token"
# (Openfire's admin has the deployment's own password again after each start)
[ $SERVER != openfire ] || printf 'secret-admin\n' | compose exec -T openfire openfirectl password admin >/dev/null 2>&1 || true
invited_by admin; made "  and one with an administrator's own invitation" $stranger irma "$token"
invited_by ann; of_ann=$token
not_made "with an account's invitation one waits" "resource-constraint" $stranger ulli "$of_ann"
not_made "somebody without one waits" "resource-constraint" $stranger ulla
not_made "  also with an invitation that is used" "" $stranger ulf "$used"
not_made "  or none at all in its place" "" $stranger ulm "nonsense$used"
code; not_made "an invited one whose name is taken" "" $stranger inga "$token"
not_made "none of these tries freed the address" "resource-constraint" $stranger uwe
made "  and that invitation is still good" $stranger ilse "$token"
sleep $((wait + 2))
made "once the time is over the account's invitation is good too" $stranger ulli "$of_ann"
not_made "  and the next one waits" "resource-constraint" $stranger uwe

now REGISTRATION_VIA=captcha REGISTRATION_INTERVAL=infinity
for w in $places; do offered $w proof; done
made "after the proof" $stranger paula
code; before=$token
now REGISTRATION=closed
for w in $places; do offered $w "refused not-allowed"; done
not_made "an invitation from before makes no account" "" $stranger cleo "$before"
if [ $SERVER = prosody ]; then     # shut twice: by mod_registration, and by the absence of what makes accounts
    out=$(compose exec -T prosody prosodyctl shell module list $DOMAIN 2>&1 </dev/null || true)
    check "Prosody has mod_registration loaded, and neither mod_register_ibr nor mod_invites_register" \
        eval 'grep -qw registration <<<"$out" && ! grep -qw "register_ibr\|invites_register" <<<"$out"'
fi
out=$(from $stranger ask "$DOMAIN" || true); check "and the server names no registration" grep -qx "feature: no" <<<"$out"
judged "nobody else is let in"
now REGISTRATION=restricted ENABLE_CAPTCHA=0
offered $stranger "refused not-allowed"
code; made "without a CAPTCHA by invitation" $stranger nora "$token"
if [ $SERVER = openfire ]; then
    check "REGISTRATION=open is refused: Openfire federates always" grep -q "for a server that federates with nobody" <<<"$(menv REGISTRATION=open || true)"
    now ENABLE_CAPTCHA=1
else
    now ENABLE_FEDERATION=no REGISTRATION=open
    for w in $places; do offered $w plain; done
    made "open: anybody" $stranger olga; made "  and at once another" $stranger otto
    judged "everybody is let in"
    now ENABLE_FEDERATION=yes FEDERATION_DOMAINS= REGISTRATION=restricted ENABLE_CAPTCHA=1
fi

if [ -n "${MUX_IMAGE:-}" ]; then
    echo "=== guests"
    check "in the server's own rooms: refused" grep -q "ENABLE_GUESTS=yes needs WITH_MUX=yes" <<<"$(menv ENABLE_GUESTS=1 || true)"
    now WITH_MUX=yes CONVERTED=1
    got=$(anon pow); check "with WITH_MUX=yes alone none ($got)" grep -q "^anonymous: refused no ANONYMOUS" <<<"$got"
    now ENABLE_GUESTS=1 GUESTS_DIFFICULTY=2
    got=$(anon nopow); check "ENABLE_GUESTS=1: not without the proof ($got)" grep -q "^anonymous: refused not-authorized" <<<"$got"
    got=$(anon pow); check "with it in ($got)" [ "$got" = "anonymous: accepted" ]
    now ENABLE_GUESTS=0
    got=$(anon pow); check "off again: none ($got)" grep -q "^anonymous: refused no ANONYMOUS" <<<"$got"
fi

if [ -z "$rootless" ]; then
    echo "=== with docs/install.md's daemon.json, which gives the networks IPv6"
    daemon=1
    sed -n '/^```json$/,/^```$/p' docs/install.md | grep -v '^```' > "$work/daemon.json"
    as_root cp "$work/daemon.json" /etc/docker/daemon.json; as_root systemctl restart docker
    mk down >/dev/null 2>&1
    now REGISTRATION_VIA="invite captcha lan" REGISTRATION_LAN="$WIDE"
    echo "      the container's own networks: $("$ENGINE" exec "$(id)" own-networks.sh)"
    for w in lan4 world4 lan6 world6 host box; do echo "      a client from $w is seen as $(seen $w)"; done
    offered lan4 plain; offered world4 proof; offered lan6 plain; offered world6 proof; offered host proof; offered box proof
fi
compose logs --no-log-prefix $SERVER > "$work/log" 2>&1 || true
check "no password in the log" eval '! grep -q "secret-" "$work/log"'
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
