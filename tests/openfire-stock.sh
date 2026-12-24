#!/usr/bin/env bash
# What a person gets from an Openfire with nothing of ours: the released
# Openfire 5.1.2 with Ignite Realtime's monitoring, httpfileupload and
# pushnotification plugins, its embedded database and its own defaults, and
# apushd beside it as the XEP-0357 App Server push.<domain>, an ordinary
# external component. No plugin, patch, property file or entry point of ours.
#
#   STOCK_IMAGE=... tests/openfire-stock.sh
#
# STOCK_IMAGE is libtacky's rig image (tests/servers/openfire there: the
# release tarball, the plugins pinned, the REST API plugin for the accounts,
# one fix of Openfire's own backported, OF-3416); it reads /rig/props.
# APUSHD_IMAGE is the daemon. Clients are tests/xmpp-client.py with SASL
# PLAIN over direct TLS (5.1.2 has no SASL2).
#
# Checked: a message online and to someone away, carbons and the archive on a
# second device, an upload, a room with its archive, a call's offer; the
# push plugin's pushes at apushd for a message, a room's message, a mention
# and a call, before and after a restart; the account probe of the gateways
# (a ping to the bare address, a chat message with no body and <no-store/>):
# nothing in the offline store, no push; a message written together with
# the receiver's first presence (RACE=40 tries; 0 skips it).
# What Openfire does not do is printed as `is:` lines, not failed: this test
# measures a server that is not ours. KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
STOCK_IMAGE=${STOCK_IMAGE:?an Openfire 5.1.2 image of libtacky\'s tests/servers/openfire}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
D=example.local NAME=of-stock-$$ S=rig-component-secret
T=$(mktemp -d "${TMPDIR:-/tmp}/of-stock.XXXXXX")
cleanup() {
    [ "${KEEP:-0}" = 1 ] && { echo "kept: $NAME $NAME-apushd, $T"; return; }
    "$ENGINE" rm -f -t 20 "$NAME-apushd" "$NAME" >/dev/null 2>&1 || true
    rm -rf "$T"
}
on_exit cleanup
mkdir -p "$T/rig" "$T/apushd"
cat > "$T/rig/props" <<P
xmpp.socket.ssl.active=true
xmpp.component.socket.active=true
xmpp.component.socket.port=5347
xmpp.component.defaultSecret=$S
adminConsole.access.allow-wildcards-in-excludes=true
plugin.restapi.enabled=true
plugin.restapi.httpAuth=secret
plugin.restapi.secret=rig-restapi-secret
P
cat > "$T/apushd/settings.json" <<J
{"component": {"componentHostname": "push.$D", "componentKey": "$S", "serverHostname": "127.0.0.1", "serverPort": 5347},
 "pushModules": {"demo": {"type": "demo"}}}
J
chmod -R a+rX "$T"
"$ENGINE" run -d --name "$NAME" --cpus "${OF_CPUS:-1.5}" --memory 1400m -v "$T/rig:/rig:ro,z" "$STOCK_IMAGE" >/dev/null
up() { [ "$("$ENGINE" exec "$NAME" curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: rig-restapi-secret' \
        http://127.0.0.1:9090/plugins/restapi/v1/users/admin 2>/dev/null)" = 200 ]; }
wait_for 240 up || { "$ENGINE" logs --tail 40 "$NAME"; exit 1; }
"$ENGINE" run -d --name "$NAME-apushd" --network "container:$NAME" --cpus 0.2 --memory 128m -e APUSHD_LOG=debug \
    -v "$T/apushd:/etc/apushd:ro,z" "$APUSHD_IMAGE" >/dev/null
c() { local cmd=$1; shift   # c COMMAND ARGS...: the client beside the server
    "$ENGINE" run --rm --network "container:$NAME" --cpus 0.5 --memory 128m -e LEGACY_LOGIN=1 \
        -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /c.py "$cmd" localhost 5223 "$@" 2>&1 || true; }
p() { local cmd=$1; shift   # p COMMAND ARGS...: the commands that take the port first
    "$ENGINE" run --rm --network "container:$NAME" --cpus 0.5 --memory 128m -e LEGACY_LOGIN=1 \
        -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /c.py "$cmd" 5223 "$@" 2>&1 || true; }
comp() { "$ENGINE" run --rm --network "container:$NAME" --cpus 0.5 --memory 128m \
        -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /c.py comptry localhost 5347 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
is() { echo "is:   $*"; }
alog() { "$ENGINE" logs "$NAME-apushd" 2>&1; }
pushes() { alog | grep -c "token=$(printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)")" || true; }
pushed() {  # pushed TOKEN WHAT COMMAND...: how many lines apushd has for TOKEN after the command
    local t=$1 what=$2 n; shift 2; n=$(pushes "$t"); "$@" >/dev/null; sleep "${WAIT:-8}"; got=$(($(pushes "$t") - n))
    echo "      $what: $got at apushd"; }
echo "      $("$ENGINE" exec "$NAME" sh -c 'ls /opt/openfire/lib/xmppserver-*.jar; ls /opt/openfire/plugins/*.jar' | xargs -n1 basename | xargs)"
for u in alice bob carol; do "$ENGINE" exec "$NAME" of-register $u $D secret-$u; done
connected() { alog | grep -q msg=connected; }
wait_for 40 connected || true
check "apushd is connected as push.$D, an external component" connected

# --- people
out=$(c register $D dave secret-dave); show
check "an account is registered from a client (XEP-0077, open by Openfire's default)" matches '^register dave: '
out=$(p xchat alice@$D secret-alice bob@$D secret-bob localhost localhost localhost); show
check "a message each way between two people online" eval 'matches "bob (localhost) got alice.s (localhost) message: yes" && matches "alice (localhost) got bob.s message: yes"'
check "the second device gets the carbon" matches "got its carbon: yes"
check "the archive has both on a device that was away" matches "archive with bob through localhost: a2b b2a"
c send alice@$D secret-alice bob@$D "while you were away" >/dev/null
out=$(c recv bob@$D secret-bob 4); show
check "a message to someone away comes at the next login" matches '^message alice@.*while you were away'
out=$(c upload alice@$D secret-alice httpfileupload.$D https://localhost:7443); show
check "a file is uploaded and read back" matches "^get through .*: 200 same"
out=$(p xmuc talk@conference.$D alice@$D secret-alice localhost bob@$D secret-bob localhost carol@$D secret-carol localhost); show
check "a room is made, three join, each hears the others" eval 'matches "room made: result" && matches "three gets two.s message: yes" && matches "two gets three.s message: yes"'
tag=$(sed -n 's/^tag //p' <<<"$out")
out=$(p mucafter talk@conference.$D "$tag" bob@$D secret-bob localhost carol@$D secret-carol localhost); show
matches "the room's archive through localhost: m2 m3" && is "a room made with the defaults, left by all: its archive is read back" ||
    is "a room made with the defaults, left by all: gone with its archive ($(grep -o 'This room is locked' <<<"$out" | head -1 || true))"

# --- push by Openfire's own plugin (XEP-0357), apushd the App Server
F="pushModule=demo"
push_round() {
    out=$(c fenable alice@$D secret-alice push.$D tok-alice offline $F); show
    check "$1: alice enables push at push.$D and signs out" matches '^push: result'
    pushed tok-alice "a message to alice, signed out" c fsend bob@$D secret-bob alice@$D message; m=$got
    pushed tok-alice "a call to alice, signed out" c fsend bob@$D secret-bob alice@$D propose; k=$got
    c fmuc bob@$D secret-bob pushroom@conference.$D bob >/dev/null
    out=$(c fenable carol@$D secret-carol push.$D tok-carol hibernate join=pushroom@conference.$D/carol $F); show
    sleep 3
    pushed tok-carol "a chat message to carol, her session held" c fsend bob@$D secret-bob carol@$D message; h=$got
    [ "$h" -ge 1 ] && is "$1: a chat message to a held session is pushed" || is "$1: a chat message to a held session is NOT pushed"
    pushed tok-carol "a room's message, carol's session held in the room" c fmuc bob@$D secret-bob pushroom@conference.$D bob groupchat; r=$got
    pushed tok-carol "the same, naming her" c fmuc bob@$D secret-bob pushroom@conference.$D bob mention:carol; n=$got
    check "$1: a message to a phone that is away is pushed" [ "$m" -ge 1 ]
    [ "$k" -ge 1 ] && is "$1: a call's offer (no body) is pushed" || is "$1: a call's offer (no body) is NOT pushed: the phone does not ring"
    [ "$r" -ge 1 ] && is "$1: a room's message is pushed to a held session" || is "$1: a room's message is NOT pushed"
    [ "$n" -ge 1 ] && is "$1: a mention in a room is pushed to a held session" || is "$1: a mention in a room is NOT pushed"
}
push_round "push"

# --- the gateways' account probe: a component asks whether an account is there
probe() {   # probe WHO: the probe to WHO@D from matrix.D; $out the answers
    out=$(comp matrix.$D $S "<iq type='get' id='p1' from='matrix.$D' to='$1@$D'><ping xmlns='urn:xmpp:ping'/></iq>" \
        "<message type='chat' id='p2' from='probe@matrix.$D' to='$1@$D'><no-store xmlns='urn:xmpp:hints'/></message>"); }
count() { c inbox $1@$D secret-$1 0 | sed -n 's/^offline: //p'; }
o=$(count alice) n=$(pushes tok-alice); probe alice; show; sleep "${WAIT:-8}"
check "the probe to an account that is away, push enabled: the ping is answered" matches '^got iq result'
check "the probe causes no push" [ "$(pushes tok-alice)" = "$n" ]
check "the probe leaves the offline store as it was ($o waiting)" [ "$(count alice)" = "$o" ]
out=$(c inbox alice@$D secret-alice 6); show
check "and nothing of the probe comes at the next login" eval '! matches "matrix.$D"'
probe nobody; show
matches '^got \(iq \(result\|error\)\|message\)' && is "the probe to an address nobody has: $(grep '^got \(iq \(result\|error\)\|message\)' <<<"$out" | xargs)" || is "the probe to an address nobody has: silence (ping and message)"
# the positive control: the same message with a body is stored and pushed
c fenable alice@$D secret-alice push.$D tok-alice offline $F >/dev/null
n=$(pushes tok-alice)
out=$(comp matrix.$D $S "<message type='chat' id='p3' from='probe@matrix.$D' to='alice@$D'><body>control</body></message>"); sleep "${WAIT:-8}"
check "the control, the same message with a body: pushed" [ "$(pushes tok-alice)" -gt "$n" ]
out=$(c inbox alice@$D secret-alice 4); show
check "the control waits in the offline store" matches "control"

# --- a restart
"$ENGINE" restart -t 30 "$NAME" >/dev/null; wait_for 240 up || { "$ENGINE" logs --tail 40 "$NAME"; exit 1; }
"$ENGINE" restart "$NAME-apushd" >/dev/null 2>&1 || true
n=$(alog | grep -c msg=connected || true)
again() { [ "$(alog | grep -c msg=connected || true)" -gt 0 ] && c fsend bob@$D secret-bob bob@$D chatstate | grep -q sent; }
wait_for 60 again || true
pushed tok-alice "after the restart, no new enable: a message to alice" c fsend bob@$D secret-bob alice@$D message
[ "$got" -ge 1 ] && is "after a restart the registration still pushes" || is "after a restart nothing is pushed until the client enables again"
push_round "after a restart"

# --- a message together with the receiver's first presence
if [ "${RACE:-40}" != 0 ]; then
    cat > "$T/race.py" <<'PY'
import importlib.util, sys, time, uuid
sp = importlib.util.spec_from_file_location("c", "/c.py"); c = importlib.util.module_from_spec(sp); sp.loader.exec_module(c)
D, n = sys.argv[1], int(sys.argv[2]); A, B = "bob@" + D, "carol@" + D
a = c.Session("localhost", 5223, A, "secret-bob"); a.s.write("<presence/>")
def got(s, t, sec):
    s.drain(sec); return any(t in "".join(e.itertext()) for e in s.events)
for mode in ("at once", "after the server answered a ping"):
    miss = late = 0
    for i in range(n):
        b = c.Session("localhost", 5223, B, "secret-carol"); b.s.write("<presence/>")
        if mode != "at once": b.ask("<ping xmlns='urn:xmpp:ping'/>"); time.sleep(.3)
        t = uuid.uuid4().hex; a.s.write("<message to='%s' type='chat' id='%s'><body>%s</body></message>" % (B, t, t))
        if not got(b, t, 2) and not got(b, t, 4):
            miss += 1; b.s.close(); time.sleep(.5)
            b = c.Session("localhost", 5223, B, "secret-carol"); b.s.write("<presence/>"); late += got(b, t, 4)
        b.s.close()
    print("race %s: %d of %d did not arrive in 6 s, %d of these came at the next login" % (mode, miss, n, late), flush=True)
PY
    c fenable carol@$D secret-carol push.$D tok-carol offline pushModule=none >/dev/null   # her held session ends
    out=$("$ENGINE" run --rm --network "container:$NAME" --cpus 0.5 --memory 128m -e LEGACY_LOGIN=1 -v "$here/xmpp-client.py:/c.py:ro,z" \
        -v "$T/race.py:/race.py:ro,z" "$PYTHON_IMAGE" python3 /race.py $D "${RACE:-40}" 2>&1 || true); show
    grep '^race' <<<"$out" | while read -r l; do is "a message written with the receiver's first presence, ${l#race }"; done
fi

out=$("$ENGINE" exec "$NAME" sh -c 'grep -hE " (ERROR|WARN) " /opt/openfire/logs/openfire.log | sed "s/^[0-9. :]*//" | cut -c1-150 | sort | uniq -c | sort -rn | head -12' 2>&1 || true)
echo "      the server's warnings and errors, by kind:"; show
exit $fail
