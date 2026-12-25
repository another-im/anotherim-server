#!/usr/bin/env bash
# The ways an operator may have push on ejabberd, side by side: what a phone
# with our app, one with a client like Conversations and one whose client
# sends no form are rung by, message by message.
#
#   tests/push-ways.sh [ours|noapush|stock|debs]    IMAGE and APUSHD_IMAGE are the images to run
#
#   ours      our image as shipped: mod_push with mod_apush
#   noapush   our image, mod_apush cut out of its ejabberd.yml: mod_push alone
#   stock     STOCK_IMAGE, ProcessOne's, on tests/probe-stock.yml
#   debs      ProcessOne's .deb on that configuration with ejabberd-mod-apush
#             of ours added by its owner, from DEBS, a directory with both
#             (PATCH=1: ejabberd-patch-captcha-pow too)
#
# ProcessOne's defaults take no MUC/Sub subscription, so on stock and debs
# off is not in the room, and nothing of it is pushed there (a note).
#
# Two accounts, each with every registration at once: off, offline and
# subscribed to a room (MUC/Sub), and hib, in the room when its sessions
# hibernated (XEP-0198). The registrations:
#   app     our app's: `ours`, an apush one at push.<domain> (a key, calls,
#           read pushes); else apushd's public path (a secret of its
#           ad-hoc command, XEP-0357 and nothing of ours at the server)
#   bare    not on `ours` (mod_apush refuses it): the same without a secret
#   conv    a secret of the client's, at a stand-in App Server
#   noform  no publish-options at all, there too
# The steps: a message; a receipt and a chat state; a room's message and a
# XEP-0513 mention there; a call and its retraction; three messages at once;
# the message read on another device; a message while a laptop of off's is
# there and has just written to the sender; ejabberd restarted, a message
# and a room's message; apushd restarted, a message. A table of the pushes
# each registration got, then the checks: whatever the way, a message, a
# room's message, a mention and a call ring every registration (but bare),
# before and after the restarts, a message to an offline account once. On
# `ours` the app's: once each, the mention flagged, the call's end and the
# read each one push, the three messages two, receipts none, the laptop's
# held. About ten minutes. KEEP=1, WORK as in tests/probe.sh. OFF="mod_..."
# leaves more modules of ejabberd.yml out; MNESIA=1 keeps everything but the
# modules that need SQL in mnesia (not a way make env offers); MOUNT_CONFIG=1
# runs this tree's ejabberd.yml on the image, as the other two do.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
mode=${1:-ours}
case $mode in ours|noapush|stock|debs) ;; *) echo "usage: $0 [ours|noapush|stock|debs]" >&2; exit 2 ;; esac
IMAGE=${IMAGE:?IMAGE=<the image of the server>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:latest}
ERL_IMAGE=$IMAGE
STOCK_IMAGE=${STOCK_IMAGE:-ghcr.io/processone/ejabberd:26.12}
DOMAIN=ways.test IP=127.0.0.1
NAME=${NAME:-anotherim-ways-$$}
state=$root/state/$DOMAIN
work=${WORK:-$(mktemp -d)}; mkdir -p "$work"; chmod 755 "$work"
loop=
cleanup() {
    [ -z "$loop" ] || kill "$loop" 2>/dev/null || true
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: $NAME, $NAME-pg, $NAME-apushd; $work"; return; fi
    local c     # one by one: a namespace's holder goes last
    for c in "$NAME-app" "$NAME-fleet" "$NAME-hold" "$NAME-apushd" "$NAME" "$NAME-pg"; do "$ENGINE" rm -f "$c" >/dev/null 2>&1 || true; done
    [ -n "${WORK:-}" ] || rm -rf "$work"
}
on_exit cleanup

make_env IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" PUSH_SERVICE=apushd-public 2>/dev/null
certs
conf=()
[ "$mode" != noapush ] || OFF="mod_apush ${OFF:-}"
case $mode in
    ours|noapush) if [ -n "${OFF:-}${MNESIA:-}${MOUNT_CONFIG:-}" ]; then
            conf_without ${OFF:-} >"$work/ejabberd.yml"
            [ "${MNESIA:-0}" != 1 ] || sed -i 's/^default_db: sql$/default_db: mnesia/; s/^auth_method: AUTH_METHOD$/auth_method: mnesia/' "$work/ejabberd.yml"
            conf=(-v "$work/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z")
        fi ;;
    debs)   # mod_push and mod_apush as mod_apush's README says
        sed 's/^  mod_push: {}$/&\n  mod_apush: {}/' \
            "$here/probe-stock.yml" >"$work/ejabberd.yml"
        debs "${DEBS:?the directory of the .debs}" "$work/ejabberd.yml" mod-apush ${PATCH:+patch-captcha-pow} ;;
    stock) IMAGE=$STOCK_IMAGE; conf=(-v "$here/probe-stock.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z") ;;
esac
apush=; case $mode in ours|debs) apush=1 ;; esac
start_server --cpus "${CPUS:-1.5}" --memory 2g ${conf[@]+"${conf[@]}"}
echo "      $mode${OFF:+, without $OFF}${PATCH:+, with ejabberd-patch-captcha-pow}${MNESIA:+, on mnesia}: $IMAGE, ejabberd $(ctl status | sed -n 's/^ejabberd \([^ ]*\) is running.*/\1/p')"
own() { sed -n "s/^EJABBERD_MACRO_$1={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"; }
nclient() { local n=$1; shift; xmpp_client --name "$NAME-$n" "container:$NAME-pg" "$@"; }
client() { xmpp_client "container:$NAME-pg" "$@"; }

python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo", "ratelimit": {"enabled": False}}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
"$ENGINE" run -d --name "$NAME-apushd" --network "container:$NAME-pg" --cpus 0.5 --memory 256m -e APUSHD_LOG=debug \
    -v "$state/apushd:/etc/apushd:ro,Z" "$APUSHD_IMAGE" >/dev/null
apushd_log() { "$ENGINE" logs "$NAME-apushd" 2>&1; }
connected() { apushd_log | grep -c msg=connected || true; }
more_connected() { [ "$(connected)" -gt "$1" ]; }
check "apushd connected" wait_for 40 more_connected 0
# the stand-in App Server, connected again after a restart of ejabberd
: >"$work/app"
( while :; do nclient app appserver 127.0.0.1 5350 "telegram.$DOMAIN" "$(own TELEGRAM_COMPONENT)" 3000 >>"$work/app" 2>/dev/null || true; sleep 1; done ) &
loop=$!
readies() { [ "$(grep -cxF ready "$work/app")" -ge "$1" ]; }
check "the stand-in App Server connected" wait_for 30 readies 1

for u in off hib bob; do ctl register $u "$DOMAIN" "secret-$u" >/dev/null; done
erl() {     # Erlang's crypto, of our image whatever server runs
    "$ENGINE" run --rm --network none --entrypoint sh "$ERL_IMAGE" -c 'cd /opt/ejabberd-[0-9]*/bin && e=$(find .. -path "*/bin/erl" -type f | head -1) &&
        b=$(find ../releases -name start_clean.boot | head -1) &&
        "$e" -boot "${b%.boot}" -boot_var RELEASE_LIB ../lib -noshell -pa ../lib/*/ebin -eval "$0"' "$1"
}
[ -z "$apush" ] || read -r pub priv < <(erl '{P, S} = crypto:generate_key(ecdh, x25519),
    io:format("~s ~s~n", [base64:encode(P), base64:encode(S)]), halt().')

room=talk@conference.$DOMAIN
client room localhost 5223 "bob@$DOMAIN" secret-bob "$room" bob >/dev/null 2>&1 || true
out=$(client room localhost 5223 "off@$DOMAIN" secret-off "$room" off 2>&1 || true)
occ_off=$(sed -n 's/^occupant id: //p' <<<"$out")
sub=; ! grep -qxF subscribed <<<"$out" || sub=1    # ProcessOne's default takes no MUC/Sub subscription
[ -n "$sub" ] || echo "note  off cannot subscribe to the room (MUC/Sub): $(tail -1 <<<"$out")"
regs="app conv noform"; [ -n "$apush" ] || regs="app bare conv noform"
phones=()
for u in off hib; do
    st=offline; [ $u = off ] || st=hibernated
    app=(pushModule=demo)
    if [ -n "$apush" ]; then app+=("apushEncryptionPublicKey=$pub" apushCalls=also apushRead=1)
    else
        out=$(client pubreg localhost 5223 "$u@$DOMAIN" "secret-$u" "push.$DOMAIN" push-module=demo "node=app-$u" "tag=acct-$u" 2>&1 || true)
        secret=$(sed -n 's/^secret: //p' <<<"$out")
        check "$u's app has a secret from push.$DOMAIN's command" [ -n "$secret" ]
        app+=("secret=$secret" "apushTag=acct-$u")
        phones+=("$u,$st,push.$DOMAIN,bare-$u,pushModule=demo$([ $u = off ] || echo ",join=$room/hib-bare")")
    fi
    j() { [ $u = off ] || echo ",join=$room/hib-$1"; }
    phones+=("$u,$st,push.$DOMAIN,app-$u,$(IFS=,; echo "${app[*]}")$(j app)")
    phones+=("$u,$st,telegram.$DOMAIN,conv-$u,secret=s3cr3t$(j conv)" "$u,$st,telegram.$DOMAIN,noform-$u$(j noform)")
done
nclient fleet fleet localhost 5223 "$DOMAIN" 1 "${phones[@]}" >"$work/fleet" 2>&1 || true
check "${#phones[@]} phones enabled push and left" bash -c 'grep -qxF ready "$0" && ! grep -q "^failed" "$0"' "$work/fleet"
grep '^failed' "$work/fleet" | sed 's/^/      /' || true
occ_hib=$(sed -n 's/^occupant hib //p' "$work/fleet" | head -1)

fp() { printf '#%s' "$(printf %s "$1" | sha256sum | cut -c1-8)"; }
got() {         # got REGISTRATION USER: its pushes so far
    case $1 in
        app|bare) apushd_log | grep -F 'msg="demo push"' | grep -c -F "token=$(fp "$1-$2") " || true ;;
        *) grep -c "^publish $1-$2 " "$work/app" || true ;;
    esac
}
kinds() {       # kinds USER FROM: the kinds of the app's pushes after the first FROM
    apushd_log | grep -F 'msg="demo push"' | grep -F "token=$(fp "app-$1") " | tail -n +$(($2 + 1)) |
        sed -n 's/.* kind=\([a-z]*\) .*/\1/p' | sort | uniq -c | awk '{printf "%s%s×%s", (NR > 1 ? "+" : ""), $2, $1}'
}
last_summary() {    # last_summary USER: the app's latest push's, opened
    local e
    [ -n "$apush" ] || return 0
    e=$(apushd_log | grep -F 'msg="demo push envelope"' | grep -F "token=$(fp "app-$1") " | sed -n 's/.*apushEncrypted="\{0,1\}\([A-Za-z0-9+/=]*\).*/\1/p' | tail -1)
    erl "<<1, Eph:32/binary, N:12/binary, T:16/binary, C/binary>> = base64:decode(<<\"$e\">>),
        Sec = crypto:compute_key(ecdh, Eph, base64:decode(<<\"$priv\">>), x25519),
        Prk = crypto:mac(hmac, sha256, <<0:256>>, Sec),
        <<K:32/binary, _/binary>> = crypto:mac(hmac, sha256, Prk, <<\"apush-v2\", 1>>),
        io:format(\"~s~n\", [crypto:crypto_one_time_aead(aes_256_gcm, K, N, C, <<\"apush-v2\">>, T, false)]), halt()." 2>/dev/null || true
}
declare -A was n
mark() { local r u; for u in off hib; do for r in $regs; do was[$r-$u]=$(got $r $u); done; done; }
echo "      step | account | $(sed 's/ / | /g' <<<"$regs") | the app's kinds" | tee "$work/table"
counted() {     # counted STEP [USERS]: the pushes since the last mark, into n[STEP-REG-USER], and a table's row
    local r u row
    for u in ${2:-off hib}; do
        row=
        for r in $regs; do n[$1-$r-$u]=$(($(got $r $u) - was[$r-$u])); row="$row | ${n[$1-$r-$u]}"; done
        echo "      $1 | $u$row | $(kinds $u ${was[app-$u]})" | tee -a "$work/table"
    done
}
window=${WINDOW:-22}    # mod_apush's push_window (20) and a little
step() {        # step NAME SECONDS COMMAND...: mark, COMMAND, SECONDS, count
    mark; "${@:3}" >/dev/null 2>&1 || echo "      ($1: the client failed)"; sleep "$2"; counted "$1"
}
both() { local u; for u in off hib; do client "$1" localhost 5223 "bob@$DOMAIN" secret-bob "$u@$DOMAIN" "${@:2}"; done; }
say() { client groupchat localhost 5223 "bob@$DOMAIN" secret-bob "$room" bob "$@"; }
step message $window both send "hello"
step receipt 6 both fsend receipt chatstate
step room $window say "to all"
# one mention for each, by its occupant id
mark
say "look, off" "$occ_off" >/dev/null 2>&1; sleep 5; m_off=$(last_summary off || true)
sleep $window
say "look, hib" "$occ_hib" >/dev/null 2>&1; sleep 5; m_hib=$(last_summary hib)
sleep $window
counted mentions
[ -z "$apush" ] || echo "      the mentions' summaries: $m_off $m_hib"
call() { local u; for u in off hib; do client fsend localhost 5223 "bob@$DOMAIN" secret-bob "$u@$DOMAIN" propose; done; }
hangup() { local u; for u in off hib; do client fsend localhost 5223 "bob@$DOMAIN" secret-bob "$u@$DOMAIN" retract; done; }
step call 5 call
step hangup 5 hangup
sleep $window
step three $((window + 6)) both send one two three
reads() { local u; for u in off hib; do client fread localhost 5223 "$u@$DOMAIN" "secret-$u" "bob@$DOMAIN" marker; done; }
step read 5 reads
sleep $window
# off's laptop writes to bob and stays 30 s; bob writes back
mark
nclient hold hold localhost 5223 "off@$DOMAIN" secret-off 30 "<message to='bob@$DOMAIN' type='chat' id='l1'><body>from the laptop</body></message>" >"$work/hold" 2>&1 &
hold=$!
wait_for 30 grep -qxF ready "$work/hold" || true
client send localhost 5223 "bob@$DOMAIN" secret-bob "off@$DOMAIN" "to the laptop" >/dev/null
sleep 4; counted laptop-there off
wait "$hold" || true
sleep 8; counted laptop-gone off
sleep $window

"$ENGINE" restart "$NAME" >/dev/null; server_up
check "after ejabberd's restart apushd connected again" wait_for 60 more_connected 1
check "and the stand-in" wait_for 60 readies 2
sleep 3
step ej-restart $window both send "after the restart"
step ej-restart-room $window say "after the restart"
c=$(connected); "$ENGINE" restart "$NAME-apushd" >/dev/null
check "apushd restarted and connected" wait_for 60 more_connected "$c"
sleep 3
step apushd-restart $window both send "after apushd's restart"

one() { [ "${n[$1-$2-$3]}" = "${4:-1}" ]; }
some() { [ "${n[$1-$2-$3]}" -ge 1 ]; }
for r in $regs; do [ $r != bare ] || continue
    for u in off hib; do
        for s in message room mentions call ej-restart apushd-restart; do
            [ -n "$sub" ] || [ $u = hib ] || case $s in room|mentions) continue ;; esac
            check "$mode, $r, $u: rung by $s (${n[$s-$r-$u]})" some $s $r $u
        done
    done
    for s in message ej-restart apushd-restart; do check "$mode, $r, off: $s once (${n[$s-$r-off]})" one $s $r off; done
    [ -z "$sub" ] || check "$mode, $r, off: the room's message after the restart, once (${n[ej-restart-room-$r-off]})" one ej-restart-room $r off
done
if [ -n "$apush" ]; then
    for u in off hib; do
        for s in message room call hangup read; do [ -n "$sub$([ $s$u = roomoff ] || echo 1)" ] || continue; check "app, $u: $s, one push (${n[$s-app-$u]})" one $s app $u; done
        check "app, $u: three messages, two pushes (${n[three-app-$u]})" one three app $u 2
        check "app, $u: a receipt and a chat state, none (${n[receipt-app-$u]})" one receipt app $u 0
    done
    check "app: the mentions flagged" eval '{ [ -z "$sub" ] || grep -q "\"mention\":true" <<<"$m_off"; } && grep -q "\"mention\":true" <<<"$m_hib"'
    check "app: held while the laptop is there, pushed when it is gone (${n[laptop-there-app-off]}, ${n[laptop-gone-app-off]})" \
        eval 'one laptop-there app off 0 && one laptop-gone app off'
fi
"$ENGINE" logs "$NAME" >"$work/ejabberd.log" 2>&1; apushd_log >"$work/apushd.log"
echo "      ejabberd's errors: $(grep -cE '\[(error|critical)\]' "$work/ejabberd.log" || true), apushd's: $(grep -cE 'level=(ERROR|WARN)' "$work/apushd.log" || true)"
grep -E '\[(error|critical)\]' "$work/ejabberd.log" | head -5 | sed 's/^/      /' || true
grep -E 'level=(ERROR|WARN)' "$work/apushd.log" | cut -c1-300 | sort -k3 | uniq -c -f2 | head -8 | sed 's/^/      /' || true
hooks_whole "$ENGINE" exec "$NAME"
exit "$fail"
