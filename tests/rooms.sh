#!/usr/bin/env bash
# WITH_MUX=no or mux: what serves the rooms, conference.<domain>. Dry by
# default (make env, make dns, make show; no image, no container: ~15 s);
# with LIVE=1 the deployment is brought up with WITH_MUX=yes and looked at
# (~3 min, images needed).
#
#   tests/rooms.sh [ejabberd|prosody|openfire]      `make test-rooms [SERVER=prosody]`
#
# Dry, checked: without WITH_MUX nothing of MUX is written; the old MUX=1 is taken in
# words; WITH_MUX=yes on a new deployment names conference.<domain> in MUX's env
# and in the server's component map, is in settings.env for the image, lets
# the guests in there, and leaves mux.<domain> out of the zone and the
# certificate, sfu.<domain> in; a change on a deployment there is, either
# way, is refused naming what is lost, the state as it was, and passes with
# CONVERTED=1; ENABLE_ROOMS_BY_JOIN: 1 on a new deployment, 0 where rooms were left
# behind; a deployment of 202612.1 that has both kinds of rooms: make env and
# make up stop with nothing changed until WITH_MUX is said; a server that cannot
# have it refuses; ejabberd's configuration without the marked lines has no
# mod_muc.
#
# LIVE=1 (IMAGE, APUSHD_IMAGE, MUX_IMAGE; this tree's ejabberd.yml and entry
# point, or prosody.cfg.lua, mounted over the image's): the server starts
# without rooms of its own, MUX connects as conference.<domain>, the
# domain's disco#items lists it and no mux.<domain>; an ordinary client makes
# a room by entering an unused address and talks there; a guest does not.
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
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$D"; return; fi
    [ "$live" != 1 ] || [ ! -f "$state/compose.env" ] || compose down -v >/dev/null 2>&1 || true
    wipe; cd "$root/state" && rm -rf -- "o.$D"
    cd "$root" && rm -rf -- norooms
}
on_exit cleanup
wipe
# a server that has its own rooms alone, for the refusal (gone at the end)
tmpserver=$root/norooms
mkdir -p "$tmpserver" && : > "$tmpserver/env.sh"

kept() { cat "$state/compose.env" "$state/settings.env" "$state/mux/env" 2>/dev/null; grep MUX_COMPONENT "$state/secrets.env"; }
out=$(menv MUX=1 || true); echo "      $(head -1 <<<"$out")"
check "MUX=1, the old name, is WITH_MUX=yes, and said" \
    eval 'grep -q "MUX is WITH_MUX now; the old name" <<<"$out" && line "$state/compose.env" WITH_MUX=1'; wipe
out=$(menv WITH_MUX=yes)
check "a deployment made new with WITH_MUX=yes: the default image, said to be a pre-release, and rooms by joining from the start" \
    eval '{ [ "$live" = 1 ] || line "$state/compose.env" MUX_IMAGE=registry.example.org/im/mux:0.4-rc5; } && { grep -q "these rooms run on a pre-release of MUX\|only from MUX 0.4.0 on" <<<"$out" || { [ "$live" = 1 ] && grep -qF "this deployment keeps its MUX, $MUX_IMAGE." <<<"$out"; }; } && line "$state/compose.env" ENABLE_ROOMS_BY_JOIN=1 && line "$state/mux/env" MUX_POLICY_CREATE_BY_PRESENCE=1 && grep -q "a client makes a room by entering an address nobody uses" <<<"$out"'
wipe; menv >/dev/null
check "without WITH_MUX: nothing of it in compose.env or settings.env" eval '! grep -q "^WITH_MUX\|mux" "$state/compose.env" && ! grep -q ROOMS "$state/settings.env"'
[ $SERVER != ejabberd ] || check "and no anonymous logins" line "$state/settings.env" EJABBERD_MACRO_AUTH_METHOD=sql
rm -f "$state/unstarted"    # as after its first make up: started
before=$(kept)
out=$(menv WITH_MUX=yes || true); echo "      $(tail -1 <<<"$out")"
check "WITH_MUX=yes on a deployment that has started: refused, naming what is lost, that nothing moves a room, and the word" \
    eval 'grep -q "WITH_MUX is fixed once a deployment has started: this one has WITH_MUX=no" <<<"$out" && grep -q "would be lost to everybody" <<<"$out" && grep -q "nothing moves a room between the server and MUX" <<<"$out" && grep -q "CONVERTED=yes" <<<"$out"'
check "and nothing is changed" [ "$(kept)" = "$before" ]
out=$(menv WITH_MUX=yes ENABLE_GUESTS=1 CONVERTED=1)
check "with CONVERTED=1 it is taken, in settings.env for the image too" eval 'line "$state/compose.env" WITH_MUX=1 && line "$state/settings.env" ROOMS=mux'
secret=$(sed -n 's/^COMPONENT_SECRET=//p' "$state/mux/env")
check "MUX is conference.<domain>, and the server's component map names it with its secret" \
    eval 'line "$state/mux/env" "MUX_DOMAIN=conference.$D" && [ -n "$secret" ] && line "$state/secrets.env" "EJABBERD_MACRO_MUX_COMPONENT={conference.$D: {password: $secret}}"'
[ $SERVER != ejabberd ] || check "the guests' services are conference.<domain> alone, anonymous logins on" \
    eval 'line "$state/settings.env" "EJABBERD_MACRO_GUEST_SERVICES=[conference.$D]" && line "$state/settings.env" "EJABBERD_MACRO_AUTH_METHOD=[sql, anonymous]"'
check "make env says what it is and what it is meant for" \
    eval 'grep -q "rooms: the group rooms (MUX) is conference.$D" <<<"$out" && grep -q "Meant for MUX 0.4.0 on" <<<"$out"'
zone=$(mk dns DOMAIN=$D IP=$IP)
check "the zone: conference and sfu, no mux" \
    eval 'grep -qE "^conference +IN A" <<<"$zone" && grep -qE "^sfu +IN A" <<<"$zone" && ! grep -qE "^mux |_tcp\.mux " <<<"$zone"'
check "the certificate's names: no mux.<domain>" [ "$(DOMAIN=$D "$root/scripts/dns.sh" certnames)" = "$D conference.$D" ]
check "make show says it" grep -q "rooms  *WITH_MUX=yes: the group rooms (MUX) as conference.$D" <<<"$(mk show DOMAIN=$D)"
check "where rooms were left behind a client makes none by joining: ENABLE_ROOMS_BY_JOIN=0, MUX told 0, and make env says why" \
    eval 'line "$state/compose.env" ENABLE_ROOMS_BY_JOIN=0 && line "$state/mux/env" MUX_POLICY_CREATE_BY_PRESENCE=0 && grep -q "a room that was left behind looks unused to MUX" <<<"$out" && grep -q "ENABLE_ROOMS_BY_JOIN=yes turns it on" <<<"$out"'
menv ENABLE_ROOMS_BY_JOIN=1 >/dev/null; menv >/dev/null
check "the operator turns it on by hand, and it stays: MUX's env says 1, its command is as it was" \
    eval 'line "$state/compose.env" ENABLE_ROOMS_BY_JOIN=1 && line "$state/mux/env" MUX_POLICY_CREATE_BY_PRESENCE=1 && [ ! -e "$state/compose.rooms.yaml" ]'
menv >/dev/null
check "a make env without WITH_MUX keeps it" eval 'line "$state/compose.env" WITH_MUX=1 && line "$state/mux/env" "MUX_DOMAIN=conference.$D"'
before=$(kept)
menv ROOMS= >/dev/null; WITH_MUX= menv >/dev/null
check "the old ROOMS= given empty is not a way back to the server's own rooms: nothing changes" [ "$(kept)" = "$before" ]
out=$(menv WITH_MUX=yes ROOMS=muc || true)
check "the old name saying another thing beside the new one is refused" grep -q 'ROOMS is the old name of WITH_MUX, and both are given' <<<"$out"
out=$(menv WITH_MUX=no || true)
check "back to the server's own is refused the same way" grep -q 'WITH_MUX is fixed once a deployment has started: this one has WITH_MUX=yes' <<<"$out"
menv WITH_MUX=no CONVERTED=1 >/dev/null
check "and with the flag taken: the server's own rooms, no MUX, its env left" \
    eval '! grep -q "^WITH_MUX\|mux" "$state/compose.env" && ! grep -q ROOMS "$state/settings.env" && [ -f "$state/mux/env" ]'
# a deployment of 202612.1 with rooms of both kinds, as that release wrote it
sed -i "s|^COMPOSE_FILE=.*|&:$(sed -n "s/^compose_$SERVER=//p" components/mux/component)|" "$state/compose.env"
echo MUX_IMAGE=registry.example.org/im/mux:0.3 >> "$state/compose.env"
before=$(kept) twice="has rooms twice.*one or the other, and nothing moves a room.*WITH_MUX=no given to make env keeps the server.s rooms.*Or stay on 202612.1"
check "rooms twice (MUX=1 of 202612.1): make env stops, with the two choices" grep -q "$twice.*Nothing was written" <<<"$(menv || true)"
check "make up too" grep -q "$twice.*Nothing was stopped" <<<"$(DOMAIN=$D ENGINE="$engine" scripts/up.sh 2>&1 || true)"
check "and make show says it" grep -q "$twice" <<<"$(mk show DOMAIN=$D)"
check "WITH_MUX=yes there needs CONVERTED=1" grep -q "WITH_MUX is fixed once" <<<"$(menv WITH_MUX=yes || true)"
check "and nothing is changed by any of them" [ "$(kept)" = "$before" ]
out=$(menv WITH_MUX=no)
check "WITH_MUX=no, said outright, is the word: MUX out, its volume named, its env left" \
    eval 'grep -q "stops, and its rooms with it. They stay in the volume mux" <<<"$out" && ! grep -qi mux "$state/compose.env" && [ -f "$state/mux/env" ]'
out=$(menv ROOMS=tackygram || true)
check "the old ROOMS with a word it never had is refused" grep -q "WITH_MUX is yes or no, not 'tackygram'" <<<"$out"
printf '%s\n' title=Example protocol=xmpp has=component compose=compose.yaml > "$tmpserver/server"
out=$(SERVERS="$SERVERS norooms" mk env DOMAIN=o.$D IP=$IP SERVER=norooms WITH_MUX=yes || true); echo "      $(head -1 <<<"$out")"
check "a server that cannot have it refuses, naming the servers that can; nothing written" \
    eval 'grep -q "SERVER=norooms cannot have the group rooms (MUX) as its rooms: it has its own alone. SERVER=ejabberd, openfire or prosody can." <<<"$out" && [ ! -e "$root/state/o.$D" ]'
check "ejabberd.yml without the lines marked WITH_MUX=no has no mod_muc, and still its other modules" \
    eval 'c=$(sed "/^  ## ROOMS=muc: begin/,/^  ## ROOMS=muc: end/d" ejabberd/ejabberd.yml); ! grep -q "^  mod_muc" <<<"$c" && grep -q "^  mod_mam:" <<<"$c" && grep -q "^  mod_muc:" ejabberd/ejabberd.yml'

if [ "$live" = 1 ]; then
    echo "--- live, WITH_MUX=yes"
    wipe
    menv WITH_MUX=yes ENABLE_GUESTS=1 $([ $SERVER = prosody ] || echo REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1) | sed 's/^/      /'
    mk certs-selfsigned DOMAIN=$D >/dev/null
    logged() { local l; l=$(compose logs --no-log-prefix "$1" 2>&1) && grep -- "$2" <<<"$l" >/dev/null; }
    compose up -d >/dev/null 2>&1
    if [ $SERVER = ejabberd ]; then
        ready() { compose exec -T ejabberd ejabberdctl status >/dev/null 2>&1; }
        wait_for 180 ready || { echo "ejabberd did not start"; compose logs --tail 40 ejabberd; exit 1; }
        # (mod_muc_admin's command, which needs mod_muc; one that is there answers)
        check "ejabberd runs, with no mod_muc" eval 'compose exec -T ejabberd ejabberdctl registered_users $D >/dev/null 2>&1 && ! compose exec -T ejabberd ejabberdctl muc_online_rooms global >/dev/null 2>&1'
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
    out=$(for w in "ownroom localhost 5223 ann@$D secret-ann tea@conference.$D ann hello" "muxroom localhost 5223 ann@$D secret-ann conference.$D lobby" \
        "guest localhost 5223 $D ann@$D lobby@conference.$D - 0"; do xmpp_client "container:$(compose ps -q $SERVER)" $w 2>&1 || true; done)
    grep "made\|created\|echo\|room create" <<<"$out" | cut -c1-300 | sed 's/^/      /'
    check "an ordinary client makes a room by entering an address nobody has, and is heard in it" \
        eval 'grep -qx "made: result" <<<"$out" && grep -q "^echo: occupant-id yes, stanza-id yes" <<<"$out"'
    check "a guest speaks in a room of our app's making, and makes none" \
        eval 'grep -qx "lobby@conference.$D message: echoed" <<<"$out" && grep -q "^room create: join refused .*Guests may not create rooms" <<<"$out"'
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
