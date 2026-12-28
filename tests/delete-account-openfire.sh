#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Deleting an account, on Openfire (tests/delete-account.sh is the other servers').
#
#   IMAGE=... tests/delete-account-openfire.sh
#
# What is said to the owner and to the operator, and what is there afterwards:
# without a fault, while the account's row or what goes with it is refused
# (a trigger), and while PostgreSQL is stopped; the same again after that, and
# the name given away. APUSHD_IMAGE is the push service's image. KEEP=1 leaves
# the containers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
: "${IMAGE:?IMAGE=<the image of Openfire>}"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false SERVER=openfire PATIENCE=90
DOMAIN=delete-openfire.test
project anotherim-delete-openfire
project_free
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
octl() { compose exec -T openfire openfirectl "$@"; }
c() { local cmd=$1; shift; xmpp_client "container:$(compose ps -q openfire)" "$cmd" localhost 5223 "$@" 2>&1 || true; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
mk env IP=127.0.0.1 SERVER=openfire WITH_WEB=no IMAGE="$IMAGE" ${APUSHD_IMAGE:+APUSHD_IMAGE="$APUSHD_IMAGE"} >/dev/null
mk certs-selfsigned >/dev/null
printf 'services:\n  openfire: {ports: !reset []}\n  turn: {ports: !reset []}\n' > "$state/rig.yaml"    # nothing on the host
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$("$here/noports.sh" "$state"):$state/rig.yaml
mk up >/dev/null 2>&1 || true
check "Openfire is up" wait_for 240 eval 'octl status >/dev/null 2>&1'
[ "$fail" = 0 ] || { compose logs --tail 60 openfire; exit 1; }
q() { compose exec -T postgres sh -c 'psql -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "$1"' sh "$1"; }
# much NAME: how much of an account there is: its row, its contacts, vCard, nodes, waiting and archived messages
much() {
    q "SELECT concat_ws(' ', (SELECT count(*) FROM ofUser WHERE username='$1'), (SELECT count(*) FROM ofRoster WHERE username='$1'),
        (SELECT count(*) FROM ofVCard WHERE username='$1'), (SELECT count(*) FROM ofPubsubItem WHERE serviceID='$1@$DOMAIN' AND nodeID='urn:test:keep'),
        (SELECT count(*) FROM ofOffline WHERE username='$1'))"
}
WHOLE="1 1 1 1 2" NONE="0 0 0 0 0"
shut() { q "SELECT count(*) FROM anotherim_tombstones WHERE username='$1' AND cleared_at IS NOT NULL"; }
signs() { grep -q "1 accepted" <<<"$(c atonce "$1@$DOMAIN" "$2" 1)"; }
somebody() {
    octl register "$1" "old-$1" >/dev/null
    c keep "$1@$DOMAIN" "old-$1" >/dev/null
    c iqxml "$1@$DOMAIN" "old-$1" "$1@$DOMAIN" set "<query xmlns='jabber:iq:roster'><item jid='bob@$DOMAIN' name='Bob'/></query>" >/dev/null
    c send bob@$DOMAIN secret-bob "$1@$DOMAIN" "words for the old one" "and more of them" >/dev/null
    wait_for 40 eval '[ "$(much '"$1"')" = "$WHOLE" ]' || echo "      ($1 has: $(much "$1"))"
}
operator() { octl unregister "$1" 2>&1 | tr '\n' ' ' | cut -c1-300 || true; }
owner() { c iqxml "$1@$DOMAIN" "old-$1" $DOMAIN set "<query xmlns='jabber:iq:register'><remove/></query>" | grep '^iq: ' || echo "no answer"; }
gone() { wait_for 60 eval '[ "$(much '"$1"') $(shut '"$1"')" = "$NONE 1" ]' && ! signs "$1" "old-$1" && ! octl register "$1" new >/dev/null 2>&1; }
whole() { [ "$(much "$1")" = "$WHOLE" ] && signs "$1" "old-$1"; }
octl register bob secret-bob >/dev/null

somebody sue; out=$(owner sue)
check "no fault: the owner is told, nothing is left, the name is shut" eval 'grep -q "^iq: result" <<<"$out" && gone sue'
somebody tom; out=$(operator tom)
check "  so is the operator" eval 'grep -q "tom is deleted" <<<"$out" && gone tom'

q "CREATE FUNCTION no() RETURNS trigger LANGUAGE plpgsql AS \$\$ BEGIN RAISE EXCEPTION 'no'; END \$\$" >/dev/null
for t in "kim ofUser DELETE" "lee anotherim_tombstones INSERT" "max anotherim_clients DELETE"; do
    u=${t%% *} t=${t#* }
    somebody "$u"; somebody "y$u"
    q "CREATE TRIGGER no BEFORE ${t#* } ON ${t% *} FOR EACH ROW EXECUTE FUNCTION no()" >/dev/null
    out=$(owner "$u"); echo "      the owner: $out"
    check "${t% *} refuses: the owner is told, and has all" eval 'grep -q "^iq: error" <<<"$out" && whole $u'
    out=$(operator "y$u"); echo "      the operator: $out"
    check "  so is the operator, and all is there" eval 'grep -q "Error: y$u is not known to be deleted" <<<"$out" && ! grep -q "y$u is deleted" <<<"$out" && whole y$u'
    q "DROP TRIGGER no ON ${t% *}" >/dev/null
    out="$(owner "$u") $(operator "y$u")"
    check "  the same again: nothing is left, the names are shut" eval 'grep -q "^iq: result.*y$u is deleted" <<<"$out" && gone $u && gone y$u'
done

# --- PostgreSQL stopped; the owner is signed in, and so is another device
somebody eve; somebody yan
cat > "$state/owner.py" <<'PY'
import sys, time
src = open("/c.py").read().split('if __name__ == "__main__"')[0]
exec(compile(src, "/c.py", "exec"), globals())
jid, password = sys.argv[1:3]
me, other = (Session("localhost", 5223, jid, password) for _ in range(2))
print("signed in", flush=True)
time.sleep(float(sys.argv[3]))
begun = time.time()
try:
    print("the owner: %s" % outcome(me.ask("<query xmlns='jabber:iq:register'><remove/></query>", "set", jid.split("@")[1])), flush=True)
except (EOFError, OSError, RuntimeError) as e:
    print("the owner: no answer, %s" % e, flush=True)
print("after %d s" % (time.time() - begun), flush=True)
try:
    other.drain(5)
    other.ask("<ping xmlns='urn:xmpp:ping'/>", "get", jid.split("@")[1])
    print("the other device: on", flush=True)
except (EOFError, OSError, RuntimeError):
    print("the other device: out", flush=True)
PY
chmod 644 "$state/owner.py"; : > "$state/owner"
"$ENGINE" run --rm --network "container:$(compose ps -q openfire)" -e PATIENCE=90 -v "$here/xmpp-client.py:/c.py:ro,z" -v "$state/owner.py:/owner.py:ro,z" \
    "$PYTHON_IMAGE" python3 /owner.py eve@$DOMAIN old-eve 15 > "$state/owner" 2>&1 & asking=$!
wait_for 20 grep -q "signed in" "$state/owner"
compose stop -t 5 postgres >/dev/null 2>&1
out=$(operator yan); echo "      the operator: $out"
wait $asking || true; sed 's/^/      /' "$state/owner"
check "PostgreSQL stopped: the owner is told, and stays signed in" eval 'grep -q "^the owner: error" "$state/owner" && grep -qx "the other device: on" "$state/owner"'
check "  the operator is not told that it is done" eval 'grep -q "Error: yan is not known to be deleted" <<<"$out" && ! grep -q "still starting" <<<"$out"'
compose start postgres >/dev/null 2>&1
wait_for 90 signs bob secret-bob || true; sleep 10
check "  PostgreSQL back: both are whole" eval 'whole eve && whole yan'
out="$(owner eve) $(operator yan)"
check "  the same again: nothing is left, the names are shut" eval 'grep -q "^iq: result.*yan is deleted" <<<"$out" && gone eve && gone yan'

out=$(octl free eve 2>&1 && octl register eve new-eve 2>&1 || true)
check "given away then, the next one finds nothing" eval 'signs eve new-eve && [ "$(much eve | cut -d" " -f2-)" = "${NONE#* }" ] && ! grep -q "words for" <<<"$(c recv eve@$DOMAIN new-eve 2)"'
exit "$fail"
