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
# clients. The laptop's own token still works after all that. Exit status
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
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME-pg" >/dev/null 2>&1 || true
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
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
