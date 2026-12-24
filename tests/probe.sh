#!/usr/bin/env bash
# Does an account exist? What a component without privileges (a gateway)
# learns from ejabberd by asking a bare JID, and what the asking leaves
# behind or wakes: an offline message, an archived one, a push.
#
#   tests/probe.sh [ours|noapush|stock]     IMAGE and APUSHD_IMAGE are the images to run
#
#   ours      our image as shipped: mod_push with mod_apush
#   noapush   our image, mod_apush cut out of its ejabberd.yml: mod_push alone
#   stock     STOCK_IMAGE, ProcessOne's, on tests/probe-stock.yml
#
# First the answers: each stanza of the list below to an account that is
# online, one that logged in and out, one that never did, a deleted one and
# one that never was; printed as a table and whole in WORK/answers.
# Then the traces: for each kind of stanza, an account that is offline, one
# hibernated (XEP-0198) and one frozen (its socket open, nothing read), each
# with a plain XEP-0357 registration at a stand-in App Server and, on
# `ours`, an apush one at apushd besides; after the asking, and time enough
# for a frozen session to be given up, the rows in the offline store and in
# the archive and the pushes of each registration. The control is a chat
# message with a body.
# Checked: <message type='headline'/> with neither body nor hint tells an
# account from nobody (nobody and a deleted one: service-unavailable; any
# account: silence) and leaves no row; the pushes as `expect` below has them.
# About five minutes. KEEP=1 leaves it running; WORK keeps the raw files.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
mode=${1:-ours}
case $mode in ours|noapush|stock) ;; *) echo "usage: $0 [ours|noapush|stock]" >&2; exit 2 ;; esac
IMAGE=${IMAGE:-dev.another.im/another-im/anotherim-server:latest}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
STOCK_IMAGE=${STOCK_IMAGE:-ghcr.io/processone/ejabberd:26.12}
DOMAIN=probe.test IP=127.0.0.1
NAME=${NAME:-anotherim-probe-$$}
state=$root/state/$DOMAIN
work=${WORK:-$(mktemp -d)}; mkdir -p "$work"
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $NAME, $NAME-pg, $NAME-apushd; $work"; return; fi
    local c     # one by one: a namespace's holder goes last
    for c in "$NAME-fleet" "$NAME-app" "$NAME-apushd" "$NAME" "$NAME-pg"; do "$ENGINE" rm -f "$c" >/dev/null 2>&1 || true; done
    [ -n "${WORK:-}" ] || rm -rf "$work"
}
on_exit cleanup

make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" 2>/dev/null
certs
conf=()
case $mode in
    noapush) conf_without mod_apush >"$work/noapush.yml"
        conf=(-v "$work/noapush.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z") ;;
    stock) IMAGE=$STOCK_IMAGE; conf=(-v "$here/probe-stock.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z") ;;
esac
chmod 755 "$work"
start_server --cpus "${CPUS:-1.5}" --memory 2g ${conf[@]+"${conf[@]}"}
echo "      $mode: $IMAGE, ejabberd $(ctl status | sed -n 's/^ejabberd \([^ ]*\) is running.*/\1/p')"
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
aclient() { local n=$1; shift; xmpp_client --name "$NAME-$n" "container:$NAME" "$@"; }

# the App Servers: apushd (its demo module logs each push) and a stand-in
if [ "$mode" = ours ]; then
    python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo", "ratelimit": {"enabled": False}}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
    "$ENGINE" run -d --name "$NAME-apushd" --network "container:$NAME-pg" --cpus 0.5 --memory 256m -e APUSHD_LOG=debug \
        -v "$state/apushd:/etc/apushd:ro,Z" "$APUSHD_IMAGE" >/dev/null
    check "apushd connected" wait_for 40 sh -c "$ENGINE logs $NAME-apushd 2>&1 | grep -q msg=connected"
fi
: >"$work/app"
aclient app appserver 127.0.0.1 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" 1200 >"$work/app" 2>&1 &
check "the stand-in App Server connected" wait_for 30 grep -qxF ready "$work/app"

# the stanzas asked with: name, then the stanza with @TO@
MSG="<message from='someone@mux.$DOMAIN' to='@TO@'"
IQ="<iq from='someone@mux.$DOMAIN' to='@TO@'"
stanza() {
    case $1 in
        nostore) echo "$MSG type='chat' id='@ID@'><no-store xmlns='urn:xmpp:hints'/></message>" ;;
        nohint) echo "$MSG type='chat' id='@ID@'/>" ;;
        store) echo "$MSG type='chat' id='@ID@'><store xmlns='urn:xmpp:hints'/></message>" ;;
        body) echo "$MSG type='chat' id='@ID@'><body>hello</body></message>" ;;
        headline) echo "$MSG type='headline' id='@ID@'/>" ;;
        headline-nostore) echo "$MSG type='headline' id='@ID@'><no-store xmlns='urn:xmpp:hints'/></message>" ;;
        ping) echo "$IQ type='get' id='@ID@'><ping xmlns='urn:xmpp:ping'/></iq>" ;;
        disco-info) echo "$IQ type='get' id='@ID@'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>" ;;
        disco-items) echo "$IQ type='get' id='@ID@'><query xmlns='http://jabber.org/protocol/disco#items'/></iq>" ;;
        vcard) echo "$IQ type='get' id='@ID@'><vCard xmlns='vcard-temp'/></iq>" ;;
        last) echo "$IQ type='get' id='@ID@'><query xmlns='jabber:iq:last'/></iq>" ;;
        version) echo "$IQ type='get' id='@ID@'><query xmlns='jabber:iq:version'/></iq>" ;;
        pep) echo "$IQ type='get' id='@ID@'><pubsub xmlns='http://jabber.org/protocol/pubsub'><items node='urn:xmpp:avatar:metadata'/></pubsub></iq>" ;;
        presence-probe) echo "<presence from='someone@mux.$DOMAIN' to='@TO@' type='probe' id='@ID@'/>" ;;
        subscribe) echo "<presence from='someone@mux.$DOMAIN' to='@TO@' type='subscribe' id='@ID@'/>" ;;
    esac
}
IQS="ping disco-info disco-items vcard last version pep presence-probe"
ALL="nostore nohint store headline headline-nostore body $IQS subscribe"
to() { local s; s=$(stanza "$1"); s=${s//@TO@/$2@$DOMAIN}; echo "${s//@ID@/$1.$2}"; }     # to KIND USER
ask_all() { xmpp_client "container:$NAME" compraw 127.0.0.1 5348 "mux.$DOMAIN" "$(own MUX_COMPONENT)" "$@"; }

# The phones: STATE-KIND for each kind of trace, all with their registrations
TRACES="nostore nohint store headline headline-nostore body iqs subscribe"
STATES="offline hibernated frozen"
pub=$(head -c 32 /dev/urandom | base64)
phones=() users="online loggedout never deleted"
phone() { phones+=("$1,$2,telegram.$DOMAIN,plain-$1"); [ "$mode" != ours ] || phones+=("$1,$2,push.$DOMAIN,apush-$1,pushModule=demo,apushEncryptionPublicKey=$pub"); }
for s in $STATES; do for t in $TRACES; do users="$users $s-$t"; phone "$s-$t" $s; done; done
phone online online
phones+=("loggedout,offline,telegram.$DOMAIN,plain-loggedout" "deleted,offline,telegram.$DOMAIN,plain-deleted")
"$ENGINE" exec "$NAME" sh -c 'd=$1; shift; for u; do ejabberdctl register "$u" "$d" "secret-$u" >/dev/null || exit 1; done' sh "$DOMAIN" $users
aclient fleet fleet localhost 5223 "$DOMAIN" 420 "${phones[@]}" >"$work/fleet" 2>&1 &
wait_for 120 grep -qxF ready "$work/fleet" || true
check "${#phones[@]} sessions enabled push" bash -c 'grep -qxF ready "$0" && ! grep -q "^failed" "$0"' "$work/fleet"
ctl unregister deleted "$DOMAIN" >/dev/null
sleep 2

# 1. the answers
cases="online loggedout never deleted nobody"
asks=(); for k in $ALL; do for u in $cases; do asks+=("$(to $k $u)"); done; done
ask_all 8 "${asks[@]}" | sed -n 's/^raw //p' >"$work/answers"
answer() {      # answer KIND USER: silence, result, or the error's condition, its text in brackets
    python3 - "$work/answers" "$1.$2" "$2@$DOMAIN" <<'PY'
import sys, xml.etree.ElementTree as ET
out = []
for line in open(sys.argv[1]):
    e = ET.fromstring(line)
    who = (e.get("from") or "").split("/")[0]
    if e.get("id") != sys.argv[2] and not (e.tag.endswith("presence") and not e.get("id") and who == sys.argv[3]):
        continue
    S = "{urn:ietf:params:xml:ns:xmpp-stanzas}"
    err = [c.tag[len(S):] + (" (%s)" % c.text if c.tag == S + "text" else "") for c in e.iter() if c.tag.startswith(S)]
    out.append(" ".join(err) or e.get("type") or e.tag.split("}")[1])
print("; ".join(out) or "silence")
PY
}
echo "      kind | $(sed 's/ / | /g' <<<"$cases")"
for k in $ALL; do
    row=; for u in $cases; do row="$row | $(answer $k $u)"; done
    echo "      $k$row"
done | tee "$work/answers.table"
for u in nobody deleted; do
    check "headline: $u is service-unavailable" grep -q '^service-unavailable' <<<"$(answer headline $u)"
done
for u in online loggedout never; do check "headline: silence for $u" [ "$(answer headline $u)" = silence ]; done

# 2. the traces
asks=()
for s in $STATES; do for t in $TRACES; do
    for k in $([ $t = iqs ] && echo "$IQS" || echo $t); do asks+=("$(to $k $s-$t)"); done
done; done
ask_all 3 "${asks[@]}" | sed -n 's/^raw //p' >"$work/answers2"
sleep "${SETTLE:-110}"
"$ENGINE" logs "$NAME" >"$work/ejabberd.log" 2>&1
[ "$mode" != ours ] || "$ENGINE" logs "$NAME-apushd" >"$work/apushd.log" 2>&1
sql "SELECT username, count(*) FROM spool GROUP BY 1" >"$work/spool"
sql "SELECT username, count(*) FROM archive GROUP BY 1" >"$work/archive"
sql "SELECT username, jid, subscription, ask FROM rosterusers" >"$work/roster"
rows() { sed -n "s/^$2|//p" "$work/$1" | grep . || echo 0; }
fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
plain() { grep -c "^publish plain-$1 " "$work/app" || true; }
sealed() { grep -F 'msg="demo push"' "$work/apushd.log" | grep -c -F "token=$(fp "apush-$1") " || true; }
expect() {      # expect STATE KIND: "SPOOL ARCHIVE PLAIN APUSH", - what is not checked
    case $1-$2 in
        *-body) echo "- + + +" ;;
        *-headline|*-iqs) [ $1 = offline -o $2 = iqs ] && echo "0 0 0 0" || echo "0 0 - 0" ;;
        *) echo "- - - -" ;;
    esac
}
agrees() { case $1 in -) ;; +) [ "$2" -ge 1 ] ;; *) [ "$2" = "$1" ] ;; esac; }
echo "      state | kind | offline store | archive | plain pushes | apush pushes"
for s in $STATES; do for t in $TRACES; do
    u=$s-$t; got="$(rows spool $u) $(rows archive $u) $(plain $u) $([ "$mode" = ours ] && sealed $u || echo 0)"
    echo "      $s | $t | ${got// / | }" | tee -a "$work/traces.table"
    want=$(expect $s $t); [ "$mode" = ours ] || want="${want% *} -"
    read -r a b c d <<<"$want"; read -r w x y z <<<"$got"
    [ "$want" = "- - - -" ] || check "$s, $t: $want ($got)" eval 'agrees $a $w && agrees $b $x && agrees $c $y && agrees $d $z'
done; done
sed 's/^/      roster: /' "$work/roster"
grep '^message online' "$work/fleet" | sed 's/^/      /' | cut -c1-260 || true
grep -E '\[(error|critical)\]' "$work/ejabberd.log" | sed 's/^/      log: /' | head || true
exit "$fail"
