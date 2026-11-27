# tests/matrix.sh's Megolm channels block (MATRIX_ONLY=megolm, run only when
# named; tests/megolm.sh, make test-megolm), sourced after scenarios.sh
# (check, has, run, want, compose, ctl, GW, tmp, DOMAIN): MUX channels whose
# traffic is Megolm in a Matrix room the gateway hosts (round nb's
# MG-DESIGN.md, mux-megolm-0), checked with real clients only:
#   dora (dora1, later dora2) and erin, frank: libtacky's device
#     (tests/matrix/device.tcl) on another.test, MUX members;
#   nina, otto (and otto@2), paul: matrix-nio with E2EE (mxdev.py) on synapse.test;
#   elle: Element Web in headless Chromium (element.mjs) on synapse.test;
# the server image with the gateway's service users (N1-N4), mux beside it
# with -matrix-gateway (compose.megolm.yaml), Synapse.
# Every body sent carries the marker `mgpt-`: none may be found in mux's
# store or ejabberd's log and database (check 8). MEGOLM_ONLY="1 2" runs
# only those scenarios' checks (the steps of the earlier ones still run).
#
#  1. dora makes a MUX room and a Megolm channel in it; erin joins the room;
#     both devices are in the channel's Matrix room M and read each other
#  2. nina (nio) invited as a Matrix guest of the channel: both ways Megolm
#  3. the same with elle in Element Web
#  4. dora's second device, linked later: the archive since her join from
#     mux at C, and live messages
#  5. nina removed: the next message is under a new session; she cannot read it
#  6. a new nio device of otto (a remaining guest) gets the next key
#  7. late joiners see nothing older: paul (Matrix, history_visibility
#     joined) and frank (MUX, the archive since his join)
#  8. on the wire: mux's store, ejabberd's log and database hold no marker,
#     mux's store holds m.room.encrypted; plain bodies at M and at C refused
#  9. mux restarted, then ejabberd (the gateway) restarted: the channel
#     works after each; what was said while mux was away reaches a device
#     that was offline

if [[ " ${MATRIX_ONLY:-} " == *" megolm "* ]]; then
    set +e
    NS_MM=https://ns.another.im/mux-megolm/0
    MUXS=mux.$DOMAIN
    DORAM=@dora:$DOMAIN
    NINAM=@nina:synapse.test
    OTTOM=@otto:synapse.test
    PAULM=@paul:synapse.test
    ELLEM=@elle:synapse.test
    dev() { compose exec -T device tclsh9.0 /rig/device.tcl "$@" 2>&1 | grep -v "^Error: executing"; }
    mxd() { compose exec -T client python3 /rig/mxdev.py "$@" 2>&1 | grep -v "^Error: executing"; }
    el() { compose exec -T element node /rig/element.mjs "$@" 2>&1; }
    xme() { compose exec -T client python3 /rig/xmppe2e.py "$@" 2>&1; }
    msc() { [ -z "${MEGOLM_ONLY:-}" ] || [[ " $MEGOLM_ONLY " == *" $1 "* ]]; }
    mck() { local n=$1; shift; msc "$n" && check "megolm $n $1" "${@:2}"; }
    val() { sed -n "$2" "$1" | head -1; }
    # and RE1 RE2 FILE: FILE has lines matching both
    and() { has "$3" "$1" && has "$3" "$2"; }
    # gone FILE BODY: the driver waited its whole time (its own timeout line)
    # and never showed BODY
    gone() { grep -q "^timeout .*$2" "$1" && ! grep -Ev '^(timeout |  seen: )' "$1" | grep -q -- "$2"; }
    # differ FILE B1 B2: nio's `sessions` lines put bodies B1 and B2 under two sessions
    sid() { sed -n "s/^session \([^ ]*\) [0-9]* .*$2.*/\1/p" "$1" | head -1; }
    differ() { local a b; a=$(sid "$1" "$2"); b=$(sid "$1" "$3"); [ -n "$a" ] && [ -n "$b" ] && [ "$a" != "$b" ]; }
    # elsid FILE BODY: Element's `session SID SENDER BODY` line's session
    elsid() { sed -n "s/^session \([^ ]*\) [^ ]* $2\$/\1/p" "$1" | head -1; }

    for u in dora erin frank; do ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null 2>&1; done
    compose exec -T device sh -c 'rm -rf /scratch/*' >/dev/null 2>&1
    # muxup: mux connected (its disco answers), within 90 s
    muxup() {
        local i
        for i in $(seq 30); do
            xme "dora@$DOMAIN" secret-dora/probe "iq:$MUXS:get:<query xmlns='http://jabber.org/protocol/disco#info'/>" 2>/dev/null |
                grep -q '^iq result' && return 0
            sleep 3
        done
        return 1
    }
    muxup
    run reg mxd nina sleep:0
    run reg2 mxd otto sleep:0
    run reg3 mxd paul sleep:0
    run reg4 el elle up

    # ---- 1. a Megolm channel, two local members
    # (the owner asks no native <join/> of her own: she is a member from the create on)
    run m1 dev dora1 up:120 caps "muxcreate:$MUXS:megroom" muxinvite
    mroom=$(val "$tmp/m1" 's/^muxroom //p')
    token=$(val "$tmp/m1" 's/^muxinvite token=//p')
    run m1e dev erin1 up:120 "muxjoin:$mroom:$token"
    run m1b dev dora1 megchan:secret
    M=$(val "$tmp/m1b" 's/^megjoined //p')
    C=$(val "$tmp/m1b" 's/^channel \([^ ]*\) .*megolm=1.*/\1/p')
    run m1c dev erin1 megwait:secret:120
    mck 1 "dora's device has a usable Matrix device: its caps name mux-megolm" has "$tmp/m1" '^caps megolm=1'
    mck 1 "dora makes a MUX room on $MUXS; erin joins it by an invite" \
        sh -c "[ -n '$mroom' ] && grep -q '^muxjoined ' '$tmp/m1e'"
    mck 1 "the channel is listed as Megolm with its Matrix room at the gateway (#..%$DOMAIN@$GW, !..:$DOMAIN)" \
        has "$tmp/m1b" "^channel [^ ]+ kind=text megolm=1 mls=0 mjid=#[^ ]*%$DOMAIN@$GW mroom=![^ ]*:$DOMAIN malias=#[^ ]*:$DOMAIN requires=.*$NS_MM"
    mck 1 "dora's device joins M" test -n "$M"
    mck 1 "erin's device sees the channel and is in M too (mux's mirror invited her; taken up at once)" \
        has "$tmp/m1c" "^megjoined $(re "$M")\$"
    run m1d dev dora1 encrypted:room:60 "state:room" "send:room:mgpt-hello-erin"
    run m1f dev erin1 "expect:room:body=mgpt-hello-erin .*enc=matrix:90" "send:room:mgpt-hello-dora"
    run m1g dev dora1 "expect:room:body=mgpt-hello-dora .*enc=matrix:90"
    mck 1 "M is encrypted (m.room.encryption, Megolm) as dora's device sees it" has "$tmp/m1d" '^state encrypted=1 .*direct=0'
    mck 1 "erin reads dora's message (enc=matrix)" has "$tmp/m1f" 'body=mgpt-hello-erin .*enc=matrix'
    mck 1 "dora reads erin's" has "$tmp/m1g" 'body=mgpt-hello-dora .*enc=matrix'

    # ---- 2. nina (nio) as a Matrix guest
    run m2 dev dora1 "meginvite:$NINAM" "meginvite:$OTTOM"
    run m2n mxd nina accept:90 history:invited
    run m2o mxd otto accept:90 history:invited
    otto_room=$(val "$tmp/m2o" 's/^joined //p')
    run m2b dev dora1 sleep:5 megmembers "send:room:mgpt-hello-guests"
    run m2c mxd nina "expect:invited:body=mgpt-hello-guests .*enc=megolm:90"
    run m2d mxd nina "send:invited:mgpt-nina-here"
    run m2e dev erin1 "expect:room:body=mgpt-nina-here .*enc=matrix:90"
    run m2f dev dora1 "expect:room:body=mgpt-nina-here .*enc=matrix:90"
    mck 2 "dora invites nina and otto as the channel's Matrix guests (mux's <invite/>)" \
        sh -c "[ \$(grep -c '^meginvite ok' '$tmp/m2') = 2 ]"
    mck 2 "nina's invite reaches synapse.test and she joins M's room" has "$tmp/m2n" "^joined !.*:$DOMAIN"
    mck 2 "<members/> lists nina joined, not local" has "$tmp/m2b" "^megmember $NINAM membership=join local=0"
    mck 2 "nina decrypts dora's message (Megolm)" has "$tmp/m2c" 'body=mgpt-hello-guests .*enc=megolm'
    mck 2 "nina's message reads on erin's device" has "$tmp/m2e" 'body=mgpt-nina-here .*enc=matrix'
    mck 2 "and on dora's" has "$tmp/m2f" 'body=mgpt-nina-here .*enc=matrix'

    # ---- 3. elle in Element Web
    run m3 dev dora1 "meginvite:$ELLEM"
    run m3b el elle accept:90:chan state:chan
    run m3c dev dora1 sleep:5 "send:room:mgpt-hello-elle"
    run m3d el elle "expect:chan:mgpt-hello-elle:90" "send:chan:mgpt-elle-here"
    run m3e dev erin1 "expect:room:body=mgpt-elle-here .*enc=matrix:90"
    run m3f mxd nina "expect:invited:body=mgpt-elle-here .*enc=megolm:90"
    mck 3 "Element gets the guest invite and joins with its Accept button" has "$tmp/m3b" "^joined !.*:$DOMAIN"
    mck 3 "Element's crypto and composer say the channel's room is encrypted" has "$tmp/m3b" '^state encrypted=1 '
    mck 3 "Element shows dora's message decrypted (Megolm)" has "$tmp/m3d" '^seen body=mgpt-hello-elle shown=decrypted enc=megolm '
    mck 3 "Element's message reads on erin's device" has "$tmp/m3e" 'body=mgpt-elle-here .*enc=matrix'
    mck 3 "and nina's (nio) decrypts it" has "$tmp/m3f" 'body=mgpt-elle-here .*enc=megolm'

    # ---- 4. dora's second device: the archive since her join, then live
    run m4 dev dora1 link:dora2
    run m4a dev dora2 up:120 "megwait:secret:90:$mroom"
    # (dora's MUX membership is her account's; should this device need its
    # own native join first, the check above fails and this one goes on)
    grep -q '^megjoined ' "$tmp/m4a" || run m4j dev dora2 "muxjoin:$mroom"
    run m4b dev dora2 "megwait:secret:120:$mroom" \
        "expect:room:body=mgpt-hello-erin .*enc=matrix:120" "expect:room:body=mgpt-nina-here .*enc=matrix:60"
    run m4c dev erin1 "send:room:mgpt-live-for-dora2"
    run m4d dev dora2 "expect:room:body=mgpt-live-for-dora2 .*enc=matrix:90" "nrows:room"
    mck 4 "dora's second device lists the channel and joins M, no join of its own asked" has "$tmp/m4a" "^megjoined $(re "$M")\$"
    mck 4 "it reads what was said before it existed, from C's archive (keys from dora's first device)" \
        and 'body=mgpt-hello-erin .*enc=matrix' 'body=mgpt-nina-here .*enc=matrix' "$tmp/m4b"
    mck 4 "and erin's next message live" has "$tmp/m4d" 'body=mgpt-live-for-dora2 .*enc=matrix'

    # ---- 5. nina removed: a new session she cannot read
    run m5 dev dora1 "megremove:$NINAM:rig" sleep:8 megmembers "send:room:mgpt-after-nina-removed"
    run m5n mxd nina "expect:invited:body=mgpt-after-nina-removed:20"
    # (nina's own driver no longer syncs a room she was put out of: otto's
    # Synapse view is where her leave is seen)
    run m5o mxd otto "expect:invited:membership=leave state_key=$NINAM:60" \
        "expect:invited:body=mgpt-after-nina-removed .*enc=megolm:90" "sessions:invited:$DORAM"
    mck 5 "dora removes nina (mux's <remove/>); <members/> no longer has her joined" \
        sh -c "grep -q '^megremove ok' '$tmp/m5' && ! grep -q '^megmember $NINAM membership=join' '$tmp/m5'"
    mck 5 "Synapse sees nina's leave (the gateway's kick over federation)" has "$tmp/m5o" "membership=leave state_key=$NINAM"
    mck 5 "dora's next message is under a new Megolm session (otto's view)" \
        differ "$tmp/m5o" mgpt-hello-guests mgpt-after-nina-removed
    mck 5 "nina cannot read it" gone "$tmp/m5n" 'body=mgpt-after-nina-removed'

    # ---- 6. otto's new nio device gets the next key
    # (the room's name is otto's first device's: this one is told it)
    run m6 mxd otto@2 "name:chan:$otto_room"
    run m6b dev dora1 sleep:8 "send:room:mgpt-for-otto2"
    run m6c mxd otto@2 "expect:chan:body=mgpt-for-otto2 .*enc=megolm:90"
    mck 6 "a new Matrix device of a remaining guest decrypts dora's next message" has "$tmp/m6c" 'body=mgpt-for-otto2 .*enc=megolm'

    # ---- 7. late joiners see nothing from before
    run m7 dev dora1 "meginvite:$PAULM"
    run m7p mxd paul accept:90 history:invited
    run m7b dev dora1 sleep:5 "send:room:mgpt-for-paul"
    run m7c mxd paul "expect:invited:body=mgpt-for-paul .*enc=megolm:90" "expect:invited:mgpt-hello-guests:10"
    hv=$(compose exec -T client python3 -c '
import json, sys, urllib.request
s = json.load(open("/tmp/mxdev-paul/session.json"))
room = s["rooms"]["invited"]
r = urllib.request.Request("http://synapse.test:8008/_matrix/client/v3/rooms/%s/state/m.room.history_visibility" % room,
                           headers={"Authorization": "Bearer " + s["token"]})
print(json.load(urllib.request.urlopen(r)).get("history_visibility"))' 2>&1)
    run m7f dev dora1 "muxinvite:$mroom"
    ftoken=$(val "$tmp/m7f" 's/^muxinvite token=//p')
    run m7g dev frank1 up:120 "muxjoin:$mroom:$ftoken" megwait:secret:120
    run m7h dev erin1 "send:room:mgpt-for-frank"
    run m7i dev frank1 "expect:room:body=mgpt-for-frank .*enc=matrix:90" "expect:room:mgpt-hello-erin:15"
    mck 7 "M's history visibility is joined" test "$hv" = joined
    mck 7 "paul, invited late, reads what is said after his join" has "$tmp/m7c" 'body=mgpt-for-paul .*enc=megolm'
    mck 7 "and nothing from before it" gone "$tmp/m7c" 'mgpt-hello-guests'
    mck 7 "frank joins the MUX room late and is in M" has "$tmp/m7g" '^megjoined '
    mck 7 "he reads what is said after his join" has "$tmp/m7i" 'body=mgpt-for-frank .*enc=matrix'
    mck 7 "and nothing from before it (C's archive from his join on)" gone "$tmp/m7i" 'mgpt-hello-erin'

    # ---- 8. on the wire: ciphertext only
    run m8 xme "dora@$DOMAIN" secret-dora/raw "join:$M/raw" sleep:3 \
        "gc:$M:mgpt-plain-at-m" "expect:type=error from=$(re "$M").*:30" \
        "gc:$C:mgpt-plain-at-c" "expect:type=error from=$(re "$C").*:30" "leave:$M/raw"
    mck 8 "a plain body into M is refused by the gateway (not-acceptable)" has "$tmp/m8" "type=error from=$(re "$M").*not-acceptable"
    mck 8 "a plain groupchat body to C is refused by mux (no MUC face)" has "$tmp/m8" "type=error from=$(re "$C")"
    # (dot names: VERBOSE's dump of $tmp skips them)
    mkdir -p "$tmp/.store"
    compose cp mux:/var/lib/mux/. "$tmp/.store/" >/dev/null 2>&1 ||
        compose exec -T mux sh -c 'cd /var/lib/mux && tar cf - .' 2>/dev/null | tar xf - -C "$tmp/.store"
    compose exec -T ejabberd sh -c 'cat /opt/ejabberd/logs/*.log* 2>/dev/null' > "$tmp/.ejlog" 2>&1
    compose exec -T ejabberd sh -c 'cd /opt/ejabberd/database && tar cf - .' 2>/dev/null > "$tmp/.ejdb.tar"
    mck 8 "mux's store is there and keeps the channel's archive as m.room.encrypted" \
        sh -c "ls '$tmp/.store' | grep -q . && grep -raq 'm.room.encrypted' '$tmp/.store'"
    mck 8 "mux's store holds no plaintext of any message (no marker)" sh -c "! grep -raq 'mgpt-' '$tmp/.store'"
    mck 8 "ejabberd's log holds none" sh -c "[ -s '$tmp/.ejlog' ] && ! grep -aq 'mgpt-' '$tmp/.ejlog'"
    mck 8 "ejabberd's database (archives, the gateway's tables) holds none" sh -c "[ -s '$tmp/.ejdb.tar' ] && ! grep -aq 'mgpt-' '$tmp/.ejdb.tar'"

    # ---- 9. restarts
    run m9a dev dora2 down
    compose restart -t 30 mux >/dev/null 2>&1
    mck 9 "mux is back after its restart (its disco answers)" muxup
    sleep 10
    run m9 dev dora1 "send:room:mgpt-after-mux-restart"
    run m9b dev erin1 "expect:room:body=mgpt-after-mux-restart .*enc=matrix:90" "send:room:mgpt-erin-after-mux-restart"
    run m9c el elle "expect:chan:mgpt-after-mux-restart:90"
    run m9d dev dora1 "expect:room:body=mgpt-erin-after-mux-restart .*enc=matrix:90"
    mck 9 "after mux restarts, the channel carries dora's message to erin" has "$tmp/m9b" 'body=mgpt-after-mux-restart .*enc=matrix'
    mck 9 "and to Element" has "$tmp/m9c" '^seen body=mgpt-after-mux-restart shown=decrypted '
    mck 9 "and erin's back to dora" has "$tmp/m9d" 'body=mgpt-erin-after-mux-restart .*enc=matrix'
    # mux away while erin writes; dora's second device offline meanwhile
    compose stop -t 30 mux >/dev/null 2>&1
    run m9e dev erin1 "send:room:mgpt-while-mux-down"
    compose start mux >/dev/null 2>&1
    muxup
    sleep 75   # the self-ping's minute, the rejoin with <history since/>
    run m9f dev dora2 up:120 "megwait:secret:120:$mroom" "expect:room:body=mgpt-while-mux-down .*enc=matrix:120"
    mck 9 "what erin said while mux was down reaches dora's device that was offline" \
        has "$tmp/m9f" 'body=mgpt-while-mux-down .*enc=matrix'
    # the gateway: ejabberd restarted (mux lives in its network namespace)
    free -g | sed -n 2p > "$tmp/mem9"
    compose restart -t 30 ejabberd >/dev/null 2>&1
    for _ in $(seq 90); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    # a half-started ejabberd (seen under host memory pressure) makes every
    # check after it meaningless: said, with the host's memory
    mck 9 "ejabberd is up again after its restart (host memory: $(cat "$tmp/mem9"))" ctl status
    # mux lives in ejabberd's network namespace: a new container for the new
    # one (a restart of the old one can fail on podman's overlay, "device or
    # resource busy")
    compose up -d --force-recreate --no-deps mux >/dev/null 2>&1
    mck 9 "mux is back after the gateway's restart" muxup
    run m9g dev dora1 online:180 sleep:20 "send:room:mgpt-after-gw-restart"
    run m9h dev erin1 online:180 "expect:room:body=mgpt-after-gw-restart .*enc=matrix:120" "send:room:mgpt-erin-after-gw-restart"
    run m9i el elle "expect:chan:mgpt-after-gw-restart:120"
    run m9j mxd otto "expect:invited:body=mgpt-erin-after-gw-restart .*enc=megolm:120"
    # mux finds its room again by its self-ping (each minute): <members/> is
    # service-unavailable until then; asked every 10 s for up to 3 minutes
    for _ in $(seq 18); do
        run m9k dev dora1 "megmembers"
        grep -q '^megmember ' "$tmp/m9k" && break
        sleep 10
    done
    mck 9 "after a gateway restart dora's message reaches erin" has "$tmp/m9h" 'body=mgpt-after-gw-restart .*enc=matrix'
    mck 9 "and Element" has "$tmp/m9i" '^seen body=mgpt-after-gw-restart shown=decrypted '
    mck 9 "erin's reaches otto (nio)" has "$tmp/m9j" 'body=mgpt-erin-after-gw-restart .*enc=megolm'
    mck 9 "mux answers <members/> after both restarts, otto still joined" has "$tmp/m9k" "^megmember $OTTOM membership=join"

    if [ "$fail" != 0 ]; then
        for p in dora1 dora2 erin1 frank1; do
            echo "--- device $p (tail):"
            compose exec -T device sh -c "tail -n 30 /scratch/$p/device.log" 2>/dev/null
        done
        echo "--- mux (tail):"; compose logs --tail 60 mux 2>&1
        echo "--- Element evidence in ${ELEMENT_SHOTS:-?}:"; ls "${ELEMENT_SHOTS:-/nonexistent}" 2>/dev/null | tail -20
    fi
fi
