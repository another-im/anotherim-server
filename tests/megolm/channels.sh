# tests/megolm.sh's scenarios, sourced by it (its functions: check, has,
# run, compose, ctl; tmp, DOMAIN): MUX channels in
# Megolm mode as they are now (libtacky's docs/protocol/megolm-0.md §5.2,
# mux's mux-0 §6.2 and mux-voice-0 §12): a channel made with `requires
# https://ns.another.im/megolm/0` whose events are groupchat stanzas at the
# channel itself, the room keys between the members' devices over Olm
# <to-device/>. The server names no claim service (megolm-0 §4.1): a device
# that is online is asked for a one-time key itself, one that is off is
# reached with its fallback key, and nobody keeps a pool. Checked with real clients, libtacky's
# device (tests/megolm/device.tcl): dora (dora1, later dora2), erin and
# frank on another.test, MUX members; mux beside the server
# (tests/compose.megolm.yaml).
# Every body sent carries the marker `mgpt-`: none may be found in mux's
# store or ejabberd's log and database (check 7). MEGOLM_ONLY="1 2" runs
# only those scenarios' checks (the steps of the earlier ones still run).
#
#  1. dora makes a MUX room and a Megolm text channel in it; erin joins the
#     room; both devices are in the channel's chat and read each other
#  2. the one-time keys without a claim service: the server names none and
#     refuses a claim; dora's device got erin's key from erin's device; no
#     device put a key into a pool
#  3. a voice channel in Megolm mode: its chat (mux-voice-0 §12), both ways
#  4. dora's second device, linked later: live messages, and what was said
#     before it existed (the keys from her first device)
#  5. erin leaves the room: dora's next message is under a new Megolm
#     session, and erin's device cannot read it
#  6. a late joiner (frank) reads what is said after his join, nothing older;
#     dora's second device, off since before frank had a device, reads what
#     he writes: he reached it with its fallback key
#  7. on the wire: a plain body and one without the Megolm event refused at
#     the channel (not-acceptable, <not-encrypted/>); mux's store keeps
#     m.room.encrypted and no marker; ejabberd's log and database none
#  8. mux restarted, stopped and started, then ejabberd: the channel works
#     after each; what was said while a device was offline reaches it

set +e     # a failed driver run is a failed check, not the end of the script
NS_MG=https://ns.another.im/megolm/0
MUXS=conference.$DOMAIN
dev() { compose exec -T device tclsh9.0 /rig/device.tcl "$@" 2>&1 | grep -v "^Error: executing"; }
plain() { compose exec -T client python3 /rig/xmpp.py "$@" 2>&1; }
msc() { [ -z "${MEGOLM_ONLY:-}" ] || [[ " $MEGOLM_ONLY " == *" $1 "* ]]; }
mck() { local n=$1; shift; msc "$n" && check "megolm $n $1" "${@:2}"; }
val() { sed -n "$2" "$1" | head -1; }
# and RE1 RE2 FILE: FILE has lines matching both
and() { has "$3" "$1" && has "$3" "$2"; }
# gone FILE BODY: the driver waited its whole time (its own timeout line)
# and never showed BODY
gone() { grep -q "^timeout .*$2" "$1" && ! grep -Ev '^(timeout |  seen: )' "$1" | grep -- "$2" >/dev/null; }
# lastdiffer FILE: the last two `outsession` lines of FILE name two sessions
lastdiffer() {
    local a b
    a=$(sed -n 's/^outsession //p' "$1" | tail -2 | head -1)
    b=$(sed -n 's/^outsession //p' "$1" | tail -1)
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ]
}

for u in dora erin frank; do ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null 2>&1; done
# contacts: a device asks another for a key where it sees its presence
for u in dora erin frank; do for v in dora erin frank; do
    [ "$u" = "$v" ] || ctl add_rosteritem "$u" "$DOMAIN" "$v" "$DOMAIN" "$v" "" both >/dev/null 2>&1
done; done
compose exec -T device sh -c 'rm -rf /scratch/*' >/dev/null 2>&1
# again SERVICE: a new container on the same volume, where podman cannot start
# the old one ("creating overlay mount ... device or resource busy")
again() { echo "      ($1: podman does not start the stopped container, a new one on its volume)"; compose up -d --force-recreate --no-deps "$1" >/dev/null 2>&1; }
# muxup: mux connected (its disco answers), within 90 s
muxup() {
    local i
    for i in $(seq 30); do
        plain "dora@$DOMAIN" secret-dora/probe "disco:$MUXS" | grep '^disco result' >/dev/null && return 0
        sleep 3
    done
    return 1
}
muxup || { echo "FAIL  MUX does not connect to the server: nothing here can work"; compose logs --tail 5 mux 2>&1; exit 1; }

# ---- 1. a Megolm text channel, two local members
run m1 dev dora1 up:120 caps "muxcreate:$MUXS:megroom" muxinvite
mroom=$(val "$tmp/m1" 's/^muxroom //p')
token=$(val "$tmp/m1" 's/^muxinvite token=//p')
run m1e dev erin1 up:120 "muxjoin:$mroom:$token"
run m1b dev dora1 megchan:secret
C=$(val "$tmp/m1b" 's/^megjoined //p')
run m1c dev erin1 "megwait:secret:120:$mroom"
mck 1 "dora's device speaks megolm/0: its caps name it" has "$tmp/m1" '^caps megolm=1'
mck 1 "dora makes a MUX room on $MUXS; erin joins it by an invite" \
    sh -c "[ -n '$mroom' ] && grep -q '^muxjoined ' '$tmp/m1e'"
mck 1 "the channel is a Megolm channel: its item requires megolm/0 (mux-0 §6.2)" \
    has "$tmp/m1b" "^channel [^ ]+ kind=text megolm=1 requires=.*$NS_MG"
mck 1 "dora's device joins the channel's chat" test -n "$C"
mck 1 "erin's device sees the channel and joins its chat" has "$tmp/m1c" "^megjoined $(re "$C")\$"
run m1d dev dora1 "send:room:mgpt-hello-erin" "outsessions:room"
run m1f dev erin1 "expect:room:body=mgpt-hello-erin .*enc=matrix:90" "send:room:mgpt-hello-dora"
run m1g dev dora1 "expect:room:body=mgpt-hello-dora .*enc=matrix:90"
mck 1 "dora's message goes as a Megolm event (megolm-0 §6) to the channel" has "$tmp/m1d" '^outsession '
mck 1 "erin reads it (enc=matrix)" has "$tmp/m1f" 'body=mgpt-hello-erin .*enc=matrix'
mck 1 "dora reads erin's" has "$tmp/m1g" 'body=mgpt-hello-dora .*enc=matrix'

# ---- 2. the one-time keys: from device to device, no claim service, no pool
run m2 plain "dora@$DOMAIN" secret-dora/claim "named:$DOMAIN" "named:dora@$DOMAIN" "claim:dora@$DOMAIN:NODEVICE"
run m2d dev dora1 claims otk
run m2e dev erin1 claims otk
otks=$(compose exec -T postgres sh -c "psql -qAt -U \"\$POSTGRES_USER\" \"\$POSTGRES_DB\" -c \"select count(*) from pubsub_node where node = '$NS_MG#otk'\"" 2>/dev/null)
mck 2 "neither the server nor an account names a claim service" \
    test "$(grep -c '^claim service named=0$' "$tmp/m2")" = 2
mck 2 "a <claim/> to an account is refused: service-unavailable (megolm-0 §4.1)" has "$tmp/m2" '^claim refused service-unavailable$'
mck 2 "a device got the other's one-time key from the device itself (a claim to its full JID)" \
    sh -c "cat '$tmp/m2d' '$tmp/m2e' | grep -E '^claim to=[^/]+/.+ device=[^ ]+ -> key ' >/dev/null"
mck 2 "no device put a key into a pool, and no account has the node (${otks:-?})" \
    sh -c "[ '$otks' = 0 ] && grep -q '^otk published=0 ' '$tmp/m2d' && grep -q '^otk published=0 ' '$tmp/m2e'"

# ---- 3. a voice channel in Megolm mode: its chat
run m3 dev dora1 "megchan:huddle:voice"
V=$(val "$tmp/m3" 's/^megjoined //p')
run m3e dev erin1 "megwait:huddle:120:$mroom"
run m3b dev dora1 "send:room:mgpt-in-the-huddle"
run m3c dev erin1 "expect:room:body=mgpt-in-the-huddle .*enc=matrix:90" "send:room:mgpt-erin-in-the-huddle"
run m3d dev dora1 "expect:room:body=mgpt-erin-in-the-huddle .*enc=matrix:90"
mck 3 "a voice channel made with requires megolm/0 is listed so" \
    has "$tmp/m3" "^channel [^ ]+ kind=voice megolm=1 requires=.*$NS_MG"
mck 3 "its chat is joined at the voice channel's own JID (mux-voice-0 §12)" \
    sh -c "[ -n '$V' ] && [ '$V' != '$C' ] && grep -q '^megjoined $(re "$V")\$' '$tmp/m3e'"
mck 3 "dora's message in the voice channel's chat reads on erin's device (Megolm)" \
    has "$tmp/m3c" 'body=mgpt-in-the-huddle .*enc=matrix'
mck 3 "and erin's on dora's" has "$tmp/m3d" 'body=mgpt-erin-in-the-huddle .*enc=matrix'

# ---- 4. dora's second device: live, then what was said before it existed
run m4 dev dora1 link:dora2
run m4a dev dora2 up:120 "megwait:secret:120:$mroom"
ddev2=$(val "$tmp/m4a" 's/^up device=\([A-Z2-7]*\) .*/\1/p')
run m4c dev erin1 "megwait:secret:30:$mroom" "send:room:mgpt-live-for-dora2"
run m4d dev dora2 "expect:room:body=mgpt-live-for-dora2 .*enc=matrix:90"
run m4b dev dora2 "expect:room:body=mgpt-hello-erin .*enc=matrix:60" "request_keys:room" \
    "expect:room:body=mgpt-hello-dora .*enc=matrix:120"
mck 4 "dora's second device lists the channel and joins its chat" has "$tmp/m4a" "^megjoined $(re "$C")\$"
mck 4 "it reads erin's next message live" has "$tmp/m4d" 'body=mgpt-live-for-dora2 .*enc=matrix'
mck 4 "and what was said before it existed, from the channel's archive (the keys from dora's first device)" \
    and 'body=mgpt-hello-erin .*enc=matrix' 'body=mgpt-hello-dora .*enc=matrix' "$tmp/m4b"

# ---- 5. erin leaves: a new session she cannot read
run m5 dev erin1 "muxleave:$mroom"
run m5b dev dora1 sleep:8 "megwait:secret:30:$mroom" "send:room:mgpt-after-erin-left" "outsessions:room"
run m5e dev erin1 "expect:$C:body=mgpt-after-erin-left:20"
mck 5 "erin leaves the MUX room" has "$tmp/m5" '^muxleft '
mck 5 "dora's next message is under a new Megolm session (megolm-0 §7)" lastdiffer "$tmp/m5b"
mck 5 "erin's device cannot read it" gone "$tmp/m5e" 'body=mgpt-after-erin-left'

# ---- 6. a late joiner sees nothing older; a device that is off
run m6a dev dora2 down
run m6f dev dora1 "muxinvite:$mroom"
ftoken=$(val "$tmp/m6f" 's/^muxinvite token=//p')
run m6g dev frank1 up:120 "muxjoin:$mroom:$ftoken" "megwait:secret:120:$mroom"
run m6h dev dora1 sleep:5 "send:room:mgpt-for-frank"
run m6i dev frank1 "expect:room:body=mgpt-for-frank .*enc=matrix:90" "expect:room:mgpt-hello-erin:15"
mck 6 "frank joins the MUX room late and is in the channel's chat" has "$tmp/m6g" '^megjoined '
mck 6 "he reads what is said after his join" has "$tmp/m6i" 'body=mgpt-for-frank .*enc=matrix'
mck 6 "and nothing from before it" gone "$tmp/m6i" 'mgpt-hello-erin'

run m6j dev frank1 "send:room:mgpt-frank-to-one-that-is-off" sleep:10 claims
run m6k dev dora2 up:120 "megwait:secret:120:$mroom" "expect:room:body=mgpt-frank-to-one-that-is-off .*enc=matrix:120"
mck 6 "frank's device asks for a one-time key of dora's second device, which is off: refused, and none from anywhere" \
    sh -c "[ -n '$ddev2' ] && grep -q 'device=$ddev2 -> service-unavailable' '$tmp/m6j' && ! grep -q 'device=$ddev2 -> key' '$tmp/m6j'"
mck 6 "which reads what he wrote when it is back (its fallback key)" has "$tmp/m6k" 'body=mgpt-frank-to-one-that-is-off .*enc=matrix'

# ---- 7. on the wire: ciphertext only
run m7 plain "dora@$DOMAIN" secret-dora/raw "plain:$C/raw:mgpt-plain-at-c"
mck 7 "a plain body in the channel is refused by mux: not-acceptable with <not-encrypted/> (megolm-0 §5.2)" \
    has "$tmp/m7" "^refused .*not-encrypted"
# (dot names: VERBOSE's dump of $tmp skips them)
mkdir -p "$tmp/.store"
compose cp mux:/var/lib/mux/. "$tmp/.store/" >/dev/null 2>&1 ||
    compose exec -T mux sh -c 'cd /var/lib/mux && tar cf - .' 2>/dev/null | tar xf - -C "$tmp/.store"
compose exec -T ejabberd sh -c 'cat /opt/ejabberd/logs/*.log* 2>/dev/null' > "$tmp/.ejlog" 2>&1
{ compose exec -T ejabberd sh -c 'cd /opt/ejabberd/database && tar cf - .'
  compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"'; } 2>/dev/null > "$tmp/.ejdb"
mck 7 "mux's store is there and keeps the channel's archive as m.room.encrypted" \
    sh -c "ls '$tmp/.store' | grep . >/dev/null && grep -raq 'm.room.encrypted' '$tmp/.store'"
mck 7 "mux's store holds no plaintext of any message (no marker)" sh -c "! grep -raq 'mgpt-' '$tmp/.store'"
mck 7 "ejabberd's log holds none" sh -c "[ -s '$tmp/.ejlog' ] && ! grep -aq 'mgpt-' '$tmp/.ejlog'"
mck 7 "ejabberd's database (mnesia and PostgreSQL: archives, PEP) holds none" sh -c "grep -aq 'COPY public.archive' '$tmp/.ejdb' && ! grep -aq 'mgpt-' '$tmp/.ejdb'"

# ---- 8. restarts
run m8a dev dora2 down
compose restart -t 30 mux >/dev/null 2>&1 || again mux
mck 8 "mux is back after its restart (its disco answers)" muxup
sleep 10
run m8 dev dora1 "send:room:mgpt-after-mux-restart"
run m8b dev frank1 "expect:room:body=mgpt-after-mux-restart .*enc=matrix:90" "send:room:mgpt-frank-after-mux-restart"
run m8d dev dora1 "expect:room:body=mgpt-frank-after-mux-restart .*enc=matrix:90"
mck 8 "after mux restarts, the channel carries dora's message to frank" has "$tmp/m8b" 'body=mgpt-after-mux-restart .*enc=matrix'
mck 8 "and frank's back to dora" has "$tmp/m8d" 'body=mgpt-frank-after-mux-restart .*enc=matrix'
# mux stopped and started again, dora's second device offline all along;
# then frank writes (the channel is mux's own: while mux is away there
# is no channel to write to), and the device catches up when it comes back
compose stop -t 30 mux >/dev/null 2>&1
sleep 5
compose start mux >/dev/null 2>&1 || again mux
muxup
sleep 75   # the self-ping's minute, the rejoins
run m8e dev frank1 "megwait:secret:60:$mroom" "send:room:mgpt-while-dora2-away"
run m8f dev dora2 up:120 "megwait:secret:120:$mroom" "expect:room:body=mgpt-while-dora2-away .*enc=matrix:120"
mck 8 "after mux was stopped and started, what frank said while dora's second device was offline reaches it (the channel's archive)" \
    has "$tmp/m8f" 'body=mgpt-while-dora2-away .*enc=matrix'
# ejabberd restarted, mux left as it is: it connects again by itself
free -g | sed -n 2p > "$tmp/mem8"
compose restart -t 30 ejabberd >/dev/null 2>&1
for _ in $(seq 90); do ctl status >/dev/null 2>&1 && break; sleep 1; done
# a half-started ejabberd (seen under host memory pressure) makes every
# check after it meaningless: said, with the host's memory
mck 8 "ejabberd is up again after its restart (host memory: $(cat "$tmp/mem8"))" ctl status
mck 8 "mux is back after ejabberd's restart" muxup
sleep 20
run m8g dev dora1 online:180 sleep:20 "send:room:mgpt-after-ej-restart"
run m8h dev frank1 online:180 "expect:room:body=mgpt-after-ej-restart .*enc=matrix:120"
mck 8 "after ejabberd's restart dora's message reaches frank" has "$tmp/m8h" 'body=mgpt-after-ej-restart .*enc=matrix'

if [ "$fail" != 0 ]; then
    for p in dora1 dora2 erin1 frank1; do
        echo "--- device $p (tail):"
        compose exec -T device sh -c "tail -n 30 /scratch/$p/device.log" 2>/dev/null
    done
    echo "--- mux (tail):"; compose logs --tail 60 mux 2>&1
fi
