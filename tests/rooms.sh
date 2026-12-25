#!/usr/bin/env bash
# ROOMS=muc or mux: what serves the rooms, conference.<domain>. Dry by
# default (make env, make dns, make show; no image, no container: ~15 s);
# with LIVE=1 the deployment is brought up with ROOMS=mux and looked at
# (~3 min, images needed).
#
#   tests/rooms.sh [ejabberd|prosody|openfire]      `make test-rooms [SERVER=prosody]`
#
# Dry, checked: without ROOMS nothing of it is written (compose.env,
# settings.env); ROOMS=mux on a new deployment turns MUX on, names
# conference.<domain> in MUX's env and in the server's component map with
# MUX's secret, leaves mux.<domain> out of the guests' services, the zone
# and the certificate's names and keeps sfu.<domain>, writes ROOMS=mux for
# the image and says what it is meant for; MUX=0 beside it is refused, and
# a name that is no part's; a change on a deployment there is, either way,
# is refused naming the conversion, the state as it was, and passes with
# ROOMS_CONVERTED=1, the secret kept and the map named anew; Openfire
# refuses it with its reason and the servers that can; make show says it;
# ejabberd's configuration without the marked lines has no mod_muc.
#
# LIVE=1 (IMAGE, APUSHD_IMAGE, MUX_IMAGE; this tree's ejabberd.yml and entry
# point, or prosody.cfg.lua, mounted over the image's): the server starts
# without rooms of its own, MUX connects as conference.<domain>, the
# domain's disco#items lists conference.<domain> and not mux.<domain>.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
D=rooms-$SERVER.test IP=127.0.0.1
state=$root/state/$D
cd "$root"
live=${LIVE:-0}
if [ "$live" = 1 ]; then
    engine=$ENGINE
    images=(IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}" MUX_IMAGE="${MUX_IMAGE:?}")
else
    engine=$here/compat/engine
    images=(REGISTRY=registry.example.org/im)
fi
mk() { make --no-print-directory -s "$@" ENGINE="$engine" "${images[@]}" 2>&1; }
menv() { mk env DOMAIN=$D IP=$IP SERVER=$SERVER "$@"; }
line() { grep -qxF "$2" "$1"; }
project anotherim-rooms-test
[ "$live" != 1 ] || project_free
compose() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):tests/compose.rooms-$SERVER.yaml:$(tests/noports.sh "$state") $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$D"; return; fi
    [ "$live" != 1 ] || [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe; cd "$root/state" && rm -rf -- "o.$D" "new.$D" "side.$D"
    cd "$root" && rm -rf -- norooms
}
on_exit cleanup
wipe
# a server that has its own rooms alone, for the refusal (gone at the end)
tmpserver=$root/norooms
mkdir -p "$tmpserver" && : > "$tmpserver/env.sh"

menv MUX=1 MUX_IMAGE=registry.example.org/im/mux:0.3 >/dev/null     # (an older line: it is kept below)
check "without ROOMS: nothing of it in compose.env or settings.env" eval '! grep -q ROOMS "$state/compose.env" "$state/settings.env"'
check "and MUX is mux.<domain>" line "$state/mux/env" "MUX_DOMAIN=mux.$D"
check "MUX beside the server's own rooms is told nothing of it" eval '! grep -q CREATE_BY_PRESENCE "$state/mux/env"'
check "  and ROOMS_BY_JOIN is not its setting" \
    grep -q 'ROOMS_BY_JOIN is for ROOMS=mux' <<<"$(menv MUX=1 ROOMS_BY_JOIN=1 || true)"
secret=$(sed -n 's/^COMPONENT_SECRET=//p' "$state/mux/env")
rm -f "$state/unstarted"    # as after its first make up: started
before=$(cat "$state/compose.env" "$state/settings.env" "$state/mux/env"; grep MUX_COMPONENT "$state/secrets.env")
out=$(menv ROOMS=mux || true); echo "      $(tail -1 <<<"$out")"
check "ROOMS=mux on a deployment that has started: refused, naming what is left behind, the conversion and the word" \
    eval 'grep -q "ROOMS is fixed once a deployment has started: this one has ROOMS=muc" <<<"$out" && grep -q "the rooms. conversion is written, not released yet" <<<"$out" && grep -q "CONVERTED=1" <<<"$out"'
check "and nothing is changed" [ "$(cat "$state/compose.env" "$state/settings.env" "$state/mux/env"; grep MUX_COMPONENT "$state/secrets.env")" = "$before" ]
out=$(menv ROOMS=mux ROOMS_CONVERTED=1)
check "with ROOMS_CONVERTED=1 it is taken" line "$state/compose.env" ROOMS=mux
check "MUX is conference.<domain> now, its secret the same" \
    eval 'line "$state/mux/env" "MUX_DOMAIN=conference.$D" && line "$state/mux/env" "COMPONENT_SECRET=$secret"'
check "the server's component map names conference.<domain> with that secret" \
    line "$state/secrets.env" "EJABBERD_MACRO_MUX_COMPONENT={conference.$D: {password: $secret}}"
check "ROOMS=mux is in settings.env, for the image" line "$state/settings.env" ROOMS=mux
[ $SERVER != ejabberd ] || check "the guests' services are conference.<domain> alone, anonymous logins on" \
    eval 'line "$state/settings.env" "EJABBERD_MACRO_GUEST_SERVICES=[conference.$D]" && line "$state/settings.env" "EJABBERD_MACRO_AUTH_METHOD=[sql, anonymous]"'
check "make env says what it is and what it is meant for" \
    eval 'grep -q "rooms: the group rooms (MUX) is conference.$D" <<<"$out" && grep -q "Meant for MUX 0.4.0 on" <<<"$out"'
zone=$(mk dns DOMAIN=$D IP=$IP)
check "the zone: conference and sfu, no mux" \
    eval 'grep -qE "^conference +IN A" <<<"$zone" && grep -qE "^sfu +IN A" <<<"$zone" && ! grep -qE "^mux |_tcp\.mux " <<<"$zone"'
check "the certificate's names: no mux.<domain>" [ "$(DOMAIN=$D "$root/dns.sh" certnames)" = "$D conference.$D" ]
check "make show says it" grep -q "ROOMS  *mux: the group rooms (MUX) as conference.$D" <<<"$(mk show DOMAIN=$D)"
# a room made by joining (ROOMS_BY_JOIN): off where rooms were converted, on for a new deployment
check "after a conversion a client makes no room by joining: ROOMS_BY_JOIN=0, MUX told 0, and make env says why" \
    eval 'line "$state/compose.env" ROOMS_BY_JOIN=0 && line "$state/mux/env" MUX_POLICY_CREATE_BY_PRESENCE=0 && grep -q "off until the old rooms are converted" <<<"$out" && grep -q "ROOMS_BY_JOIN=1 turns it on" <<<"$out"'
out=$(menv ROOMS_BY_JOIN=1); menv >/dev/null
check "the operator turns it on by hand, and it stays: MUX's env says 1, its command is as it was" \
    eval 'line "$state/compose.env" ROOMS_BY_JOIN=1 && line "$state/mux/env" MUX_POLICY_CREATE_BY_PRESENCE=1 && [ ! -e "$state/compose.rooms.yaml" ]'
[ "$live" = 1 ] || {
    # MUX's image: the deployment keeps the one it names; as the rooms the default is the 0.4 line
    check "a deployment that had MUX beside its rooms keeps that image as the rooms, and is told what a newer one gives" \
        eval 'line "$state/compose.env" MUX_IMAGE=registry.example.org/im/mux:0.3 && grep -q "the deployment runs registry.example.org/im/mux:0.3, this tree would take registry.example.org/im/mux:0.4.0-rc2: make env DOMAIN=$D IP=... MUX_IMAGE=registry.example.org/im/mux:0.4.0-rc2 and make up" <<<"$out" && grep -q "an ordinary client makes a room by joining only from MUX 0.4.0 on" <<<"$out"'
    out=$(mk env DOMAIN=new.$D IP=$IP SERVER=$SERVER ROOMS=mux)
    check "a deployment made new with ROOMS=mux has the 0.4 line by default, and make env says that it is a pre-release" \
        eval 'line "$root/state/new.$D/compose.env" MUX_IMAGE=registry.example.org/im/mux:0.4.0-rc2 && grep -q "these rooms run on a pre-release of MUX (registry.example.org/im/mux:0.4.0-rc2)" <<<"$out"'
    mk env DOMAIN=side.$D IP=$IP SERVER=$SERVER MUX=1 >/dev/null
    check "MUX=1 beside the server's own rooms has the same default" line "$root/state/side.$D/compose.env" MUX_IMAGE=registry.example.org/im/mux:0.4.0-rc2
    check "a deployment made new with ROOMS=mux: on from the start" \
        eval 'line "$root/state/new.$D/compose.env" ROOMS_BY_JOIN=1 && line "$root/state/new.$D/mux/env" MUX_POLICY_CREATE_BY_PRESENCE=1 && grep -q "a client makes a room by entering an address nobody uses" <<<"$out"'
}
menv >/dev/null
check "a make env without ROOMS keeps it" eval 'line "$state/compose.env" ROOMS=mux && line "$state/mux/env" "MUX_DOMAIN=conference.$D"'
before2=$(cat "$state/compose.env" "$state/settings.env" "$state/mux/env")
out=$(menv ROOMS= || true)
check "ROOMS= given empty is not a way back to the server's own rooms: it is as not given, and nothing changes" \
    eval 'line "$state/compose.env" ROOMS=mux && line "$state/settings.env" ROOMS=mux && line "$state/mux/env" "MUX_DOMAIN=conference.$D" && [ "$(cat "$state/compose.env" "$state/settings.env" "$state/mux/env")" = "$before2" ]'
out=$(menv MUX=0 || true)
check "MUX=0 beside it is refused" grep -q 'MUX=0 beside it cannot be' <<<"$out"
out=$(menv ROOMS=muc || true)
check "back to muc is refused the same way" grep -q 'ROOMS is fixed once a deployment has started: this one has ROOMS=mux' <<<"$out"
menv ROOMS=muc ROOMS_CONVERTED=1 >/dev/null
check "and with the flag taken: mux.<domain> again in MUX's env and the map, the secret kept, no ROOMS line" \
    eval 'line "$state/mux/env" "MUX_DOMAIN=mux.$D" && line "$state/secrets.env" "EJABBERD_MACRO_MUX_COMPONENT={mux.$D: {password: $secret}}" && ! grep -q ROOMS "$state/compose.env" "$state/settings.env"'
out=$(menv ROOMS=tackygram || true)
check "ROOMS names muc or a part that can be the rooms" grep -q "ROOMS is muc or mux, not 'tackygram'" <<<"$out"
printf '%s\n' title=Example protocol=xmpp has=component compose=compose.yaml > "$tmpserver/server"
out=$(mk env DOMAIN=o.$D IP=$IP SERVER=norooms ROOMS=mux || true); echo "      $(head -1 <<<"$out")"
check "a server that cannot have it refuses, naming the servers that can; nothing written" \
    eval 'grep -q "SERVER=norooms cannot have the group rooms (MUX) as its rooms: it has its own alone. SERVER=ejabberd, openfire or prosody can." <<<"$out" && [ ! -e "$root/state/o.$D" ]'
check "ejabberd.yml without the lines marked ROOMS=muc has no mod_muc, and still its other modules" \
    eval 'c=$(sed "/^  ## ROOMS=muc: begin/,/^  ## ROOMS=muc: end/d" ejabberd/ejabberd.yml); ! grep -q "^  mod_muc" <<<"$c" && grep -q "^  mod_mam:" <<<"$c" && grep -q "^  mod_muc:" ejabberd/ejabberd.yml'

if [ "$live" = 1 ]; then
    echo "--- live, ROOMS=mux"
    wipe
    menv ROOMS=mux $([ $SERVER = prosody ] || echo POW_DIFFICULTY=1) | sed 's/^/      /'
    mk certs-selfsigned DOMAIN=$D >/dev/null
    logged() { local l; l=$(compose logs --no-log-prefix "$1" 2>&1) && grep -- "$2" <<<"$l" >/dev/null; }
    compose up -d >/dev/null 2>&1
    if [ $SERVER = ejabberd ]; then
        ready() { compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1; }
        wait_for 180 ready || { echo "ejabberd did not start"; compose logs --tail 40 ejabberd; exit 1; }
        check "ejabberd runs, with no mod_muc" eval '! compose exec -T ejabberd ejabberdctl modules_loaded 2>/dev/null | grep -qx mod_muc || ! compose exec -T ejabberd ejabberdctl muc_online_rooms global >/dev/null 2>&1'
        compose exec -T ejabberd ejabberdctl register ann $D secret-ann >/dev/null
    elif [ $SERVER = openfire ]; then
        ready() { compose exec -T openfire openfirectl status 2>/dev/null | grep 'is running' >/dev/null; }
        wait_for 240 ready || { echo "Openfire did not start"; compose logs --tail 40 openfire; exit 1; }
        check "Openfire runs" ready
        compose exec -T openfire openfirectl register ann secret-ann >/dev/null 2>&1 || true
    else
        ready() { compose exec -T prosody prosodyctl shell "server:version()" >/dev/null 2>&1; }
        wait_for 180 ready || { echo "Prosody did not start"; compose logs --tail 40 prosody; exit 1; }
        check "Prosody runs" ready
        compose exec -T prosody prosodyctl register ann $D secret-ann >/dev/null 2>&1 || true
    fi
    wait_for 120 logged mux "connected as conference.$D" || true
    check "MUX is connected as conference.$D" logged mux "connected as conference.$D"
    check "and not as mux.$D" eval '! logged mux "connected as mux.$D"'
    out=$(xmpp_client "container:$(compose ps -q $SERVER)" raw localhost 5223 ann@$D secret-ann 2>&1 || true)
    items=$("$ENGINE" run --rm --network "container:$(compose ps -q $SERVER)" -v "$here/xmpp-client.py:/c.py:ro,Z" "$PYTHON_IMAGE" python3 -c '
import importlib.util, sys, uuid
spec = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
s, _ = c.sasl2_password("localhost", 5223, sys.argv[1], sys.argv[2], str(uuid.uuid4()))
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#items\"/>", "d1", "get", sys.argv[3])
print(" ".join(sorted(i.get("jid") for i in r.iter("{http://jabber.org/protocol/disco#items}item"))))
r = c.ask(s, "<query xmlns=\"http://jabber.org/protocol/disco#info\"/>", "d2", "get", "conference." + sys.argv[3])
print("conference identities: " + " ".join(sorted("%s/%s" % (i.get("category"), i.get("type")) for i in r.iter("{http://jabber.org/protocol/disco#info}identity"))))
s.close()' "ann@$D" secret-ann "$D" 2>&1 || true)
    sed 's/^/      /' <<<"$items"
    check "the domain's disco#items lists conference.$D and no mux.$D" \
        eval 'grep -qw "conference.$D" <<<"$(head -1 <<<"$items")" && ! grep -qw "mux.$D" <<<"$(head -1 <<<"$items")"'
    check "conference.$D answers disco#info as a conference service" grep -q '^conference identities: .*conference/' <<<"$items"
    [ $SERVER != ejabberd ] || hooks_whole compose exec -T ejabberd
    [ $fail = 0 ] || { compose ps; compose logs --tail 25 mux; }
fi

[ "$live" != 1 ] || log_clean
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
