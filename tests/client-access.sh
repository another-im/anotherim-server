#!/usr/bin/env bash
# Client access management end to end (mod_client_access, XEP-0494
# urn:xmpp:cam:0): the image with its own configuration and the environment
# `make env` writes, real clients over SASL2 with Bind 2.
#
#   tests/client-access.sh [IMAGE]    `make test-client-access`; IMAGE defaults to the Makefile's
#
# Checked: ann's account lists the namespace in its disco#info (to her);
# her laptop lists four clients, each by the device its SASL2 user agent
# named: the phone hibernated (XEP-0198, its connection lost) and still
# "connected", holding a FAST token; the tablet not connected, holding a
# token; the desk and the laptop online, the laptop with its push
# registration; live sessions with their address and resource. Revoking
# the phone ends its hibernation (a password login asking to resume it is
# told failed) and its token (refused); revoking the tablet its token;
# revoking the desk ends its stream with a policy-violation stream error;
# an unknown id is item-not-found. The list after holds the laptop and the
# phone's new password login only. Bob may neither list nor revoke ann's
# clients. The laptop's own token still works after all that. Then a new
# password, changed on one device: the others out within a second, the held
# one too, and no push for them (a stand-in for the push service counts);
# set by the administrator: everybody out. Exit status
# 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=cam.test
IP=192.0.2.7
NAME=anotherim-server-cam-test-$$
state=$root/state/$DOMAIN

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg"; else
        "$ENGINE" rm -fv "$NAME-push" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -fv "$NAME-pg" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

make_env
certs
start_server
ctl register ann "$DOMAIN" secret-ann >/dev/null
ctl register bob "$DOMAIN" secret-bob >/dev/null

out=$(client cam localhost 5223 "ann@$DOMAIN" secret-ann "bob@$DOMAIN" secret-bob 2>&1 || true)
echo "$out" | sed 's/^/      /'
first=$(sed -n '/^list: /,/^revoke phone/p' <<<"$out")
after=$(sed -n '/^revoke unknown/,/^other list/p' <<<"$out")

check "her account offers urn:xmpp:cam:0 to her" has "disco: yes"
check "four clients listed" grep -qxF "list: 4" <<<"$first"
check "the phone: hibernated, still connected, a token, its address and resource" \
    grep -qxF "client phone type=session connected=true auth=fast,password permission=unrestricted state=hibernated ip=yes push=0 resource=yes" <<<"$first"
check "the tablet: not connected, a token" \
    grep -qxF "client tablet type=access connected=false auth=fast,password permission=unrestricted state=- ip=no push=0 resource=no" <<<"$first"
check "the desk: online" \
    grep -qxF "client desk type=session connected=true auth=password permission=unrestricted state=online ip=yes push=0 resource=yes" <<<"$first"
check "the laptop: online, a token, its push registration" \
    grep -qxF "client laptop type=session connected=true auth=fast,password permission=unrestricted state=online ip=yes push=1 resource=yes" <<<"$first"
check "revoking the phone is answered" has "revoke phone: result"
check "its token is gone" grep -q "^phone token: refused" <<<"$out"
check "and its hibernation: no resumption" has "phone resume: failed"
check "revoking the tablet is answered" has "revoke tablet: result"
check "its token is gone" grep -q "^tablet token: refused" <<<"$out"
check "revoking the desk is answered" has "revoke desk: result"
check "and ends its stream with policy-violation" has "desk: stream error policy-violation"
check "an unknown id is item-not-found" has "revoke unknown: error item-not-found"
check "after: the laptop and the phone's new password login" \
    [ "$(grep -E '^(list:|client) ' <<<"$after" | sed 's/ ip=.*//' | sort | tr '\n' ,)" \
      = "client laptop type=session connected=true auth=fast,password permission=unrestricted state=online,client phone type=access connected=false auth=password permission=unrestricted state=-,list: 2," ]
check "bob may not list her clients" has "other list: error forbidden"
check "nor revoke one" has "other revoke: error forbidden"
check "the laptop's own token is untouched" has "laptop token: accepted"
check "no module error in the log" sh -c "! $ENGINE logs $NAME 2>&1 | grep -E 'mod_client_access.*(error|crash)|Failed to process iq'"

# --- a new password: every other device is out, its push with it
ctl register dora "$DOMAIN" secret-dora >/dev/null
secret=$(sed -n 's/^EJABBERD_MACRO_PUSH_COMPONENT={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p' "$state/secrets.env")
"$ENGINE" run -d --rm --log-driver "$RIG_LOG" --name "$NAME-push" --network "container:$NAME-pg" -v "$here/xmpp-client.py:/c.py:ro,z" \
    "$PYTHON_IMAGE" python3 -u /c.py appserver 127.0.0.1 5347 "push.$DOMAIN" "$secret" 300 >/dev/null
pushed() { "$ENGINE" logs "$NAME-push" 2>&1 | sed -n 's/^publish \([a-z]*\)-node .*/\1/p' | sort -u | xargs; }
wait_for 20 eval '"$ENGINE" logs "$NAME-push" 2>&1 | grep -x ready >/dev/null' || true
out=$(client pwends localhost 5223 "dora@$DOMAIN" secret-dora new-dora "push.$DOMAIN" 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "a password change that is refused ends nobody" has "a refused change: refused" "the tablet after it: open"
check "one that is done ends the other device within a second" has "the change: result" "the tablet: stream error reset, within a second"
check "and the held one, and both their tokens" \
    has "the phone's held session: gone" "the tablet's token: refused" "the phone's token: refused"
check "the device that changed it stays" has "the laptop: online"
sleep 2; before=$(pushed)
client send localhost 5223 "bob@$DOMAIN" secret-bob "dora@$DOMAIN" "are you there" >/dev/null 2>&1 || true
wait_for 20 eval '[[ " $(pushed) " == *" laptop "* ]]' || true; sleep 5
check "a message then rings the device that changed it, and no other (rung: $(pushed); before it: ${before:-none})" [ "$(pushed)" = laptop ]
out=$(client pwlate localhost 5223 "bob@$DOMAIN" secret-bob new-bob 2>&1 || true)
echo "$out" | sed 's/^/      /'
check "who was signing in with the old password at that moment is out too" \
    eval 'has "the change: result" && grep -E "^the old password on a stream from before: (refused|stream error reset|closed)" <<<"$out" >/dev/null &&
          grep -E "^signed in before, bound after: (stream error reset|closed)" <<<"$out" >/dev/null && ! grep "token: accepted" <<<"$out" >/dev/null'
check "and who signs in with the new one stays" has "the new password: open" "the device that changed it: open"
client classic localhost 5223 "dora@$DOMAIN" new-dora 120 >"$state/classic" 2>&1 & classic=$!
wait_for 60 grep -qx "bind: result" "$state/classic" || true
t=$SECONDS
ctl change_password dora "$DOMAIN" third-dora >/dev/null
wait "$classic" || true
check "a password set by the administrator ends every session, one that was signed in ($((SECONDS - t)) s)" \
    eval '[ $((SECONDS - t)) -lt 30 ] && grep -qx "bind: result" "$state/classic" && ! grep -qx done "$state/classic"'
"$ENGINE" rm -fv "$NAME-push" >/dev/null 2>&1 || true
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
