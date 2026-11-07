# tests/matrix.sh's checks, sourced by it (the functions check, mx, xmpp,
# ctl, fed and compose are its). One numbered block per item of the WP1
# list in matrix-e2ee-design.md §4.2; every check is one line. Matrix users
# are bob, carol and dave on synapse.test (mx.py), the XMPP user ann on
# another.test (xmpp.py), with bob as the JID bob%synapse.test@matrix.another.test.
# MATRIX_ONLY="1 2" runs those blocks alone (the rig's own setup always runs).

set +e     # a failed driver run is a failed check, not the end of the script
ANN="ann@another.test secret-ann"
GW=matrix.another.test
BOB=bob%synapse.test@$GW
CAROL=carol%synapse.test@$GW
DAVE=dave%synapse.test@$GW
tmp=$(mktemp -d)
trap '[ "${VERBOSE:-0}" = 1 ] && for f in "$tmp"/*; do case $f in *.err|*.json) ;; *) sed "s|^|  [${f##*/}] |" "$f";; esac; done; rm -rf "$tmp"; cleanup' EXIT

want() { [ -z "${MATRIX_ONLY:-}" ] || [[ " $MATRIX_ONLY " == *" $1 "* ]]; }
# has FILE REGEX: FILE (a driver's output) has a line matching REGEX, other
# than a driver's own `timeout REGEX` or `  seen: ...` lines
has() { grep -Ev '^(timeout |  seen: )' "$1" | grep -Eq -- "$2"; }
# run NAME DRIVER ARGS...: a driver's run, its output kept in $tmp/NAME
# (its errors in $tmp/NAME.err)
run() {
    local n=$1; shift
    "$@" > "$tmp/$n" 2> "$tmp/$n.err"; local rc=$?
    [ "${VERBOSE:-0}" = 1 ] && sed "s/^/  [$n] /" "$tmp/$n"
    return $rc
}
# bg NAME DRIVER ARGS...: the same in the background (wait for it with wait)
bg() { local n=$1; shift; "$@" > "$tmp/$n" 2> "$tmp/$n.err" & }
# hasid FILE PREFIX ID: FILE has PREFIX followed by ID, an id a driver
# printed earlier (none is a failure, not a match of anything)
hasid() { [ -n "$3" ] && has "$1" "$2$(re "$3")"; }
# re TEXT: TEXT as a regex of itself (an event id starts with `$`)
re() { printf '%s' "$1" | sed 's/[]$.*+?^(){}|[\\]/\\&/g'; }
# logged REGEX REGEX2: ejabberd's own log file has a line matching REGEX
# and REGEX2 (case-insensitive), polled for up to a minute. Not `compose
# logs`: podman's journald driver drops lines when the rig (or a rig
# beside it) is busy, and block 7's check failed that way in full runs.
logged() {
    local _
    for _ in $(seq 30); do
        compose exec -T ejabberd sh -c 'cat /opt/ejabberd/logs/ejabberd.log*' 2>/dev/null |
            grep -E -- "$1" | grep -Eqi -- "$2" && return 0
        sleep 2
    done
    return 1
}
# rx NAME STEP...: ann online in the background, receiving, before what she
# is to receive is sent (a Bind 2 session gets nothing kept offline: its
# client catches up from the archive)
rx() { local n=$1; shift; bg "$n" xmpp $ANN "$@"; sleep 3; }

# ---- 1. the federation endpoints
if want 1; then
    run key fed GET /_matrix/key/v2/server
    check "1 key/v2/server: another.test's key ed25519:anotherim, signed" \
        has "$tmp/key" '^200 .*"server_name":"another.test".*"ed25519:anotherim"'
    run ver fed GET /_matrix/federation/v1/version
    check "1 federation/v1/version names the fork" \
        has "$tmp/ver" '^200 .*"name":"ejabberd/mod_matrix_gw-tacky"'
    run vcard xmpp $ANN "vcard:Ann Example"
    run prof fed GET '/_matrix/federation/v1/query/profile?user_id=@ann:another.test&field=displayname'
    check "1 query/profile: ann's vCard nickname as displayname" \
        has "$tmp/prof" '^200 .*"displayname":"Ann Example"'
    run prof2 fed GET '/_matrix/federation/v1/query/profile?user_id=@nobody:another.test'
    check "1 query/profile: an unknown user is M_NOT_FOUND" has "$tmp/prof2" '^404 .*M_NOT_FOUND'
    run mxprof mx bob profile:@ann:another.test
    check "1 Synapse reads ann's display name over federation" has "$tmp/mxprof" '^profile Ann Example$'
fi

# ---- 2. direct chats both ways
if want 2; then
    rx ann1 "expect:type=chat from=$BOB/?.* body=hello-ann:30"
    run dm mx bob dm:@ann:another.test send:dm:hello-ann
    wait
    check "2 bob's direct chat invite (is_direct) and first message reach ann" has "$tmp/ann1" "body=hello-ann"
    run bobj mx bob "expect:dm:membership=join state_key=@ann:another.test:30"
    check "2 the gateway joins ann to bob's direct room" has "$tmp/bobj" "membership=join"
    run ann2 xmpp $ANN "sendn:$BOB:from-ann:10"
    run bob2 mx bob "count:dm:m.room.message from=@ann:another.test body=from-ann [0-9]+:10:30"
    check "2 ten messages ann -> bob, in bob's room" has "$tmp/bob2" '^count 10$'
    rx ann3 "count:type=chat from=$BOB.* body=from-bob [0-9]+:10:30"
    run bob3 mx bob sendn:dm:from-bob:10
    wait
    check "2 ten messages bob -> ann" has "$tmp/ann3" '^count 10$'
    # corrections: ann's own message by its XMPP id, bob's by its event id
    run ann4 xmpp $ANN "send:$BOB:to-correct" sleep:1 "correct:$BOB:last:corrected-by-ann"
    run bob4 mx bob "expect:dm:body=to-correct:30" "expect:dm:relates=m.replace:\\\$[^ ]+ new=corrected-by-ann:30"
    check "2 ann's XEP-0308 correction is bob's m.replace of the same event" \
        test "$(sed -n 's/.* id=\([^ ]*\)$/\1/p' "$tmp/bob4" | head -1)" = "$(sed -n 's/.*relates=m.replace:\([^ ]*\) .*/\1/p' "$tmp/bob4")"
    run bob5 mx bob send:dm:bob-original
    bobev=$(sed -n 's/^sent //p' "$tmp/bob5")
    rx ann5 "expect:body=bob-corrected replace=:30"
    run bob6 mx bob "edit:dm:$bobev:bob-corrected"
    wait
    check "2 bob's m.replace is ann's XEP-0308 correction of bob's message" hasid "$tmp/ann5" "replace=" "$bobev"
    # reactions
    run ann6 xmpp $ANN "react:$BOB:$bobev:👍"
    run bob7 mx bob "expect:dm:m.reaction from=@ann:another.test relates=m.annotation:$(re "$bobev") key=👍:30"
    check "2 ann's XEP-0444 reaction is bob's m.reaction" has "$tmp/bob7" 'key=👍'
    run ann7 xmpp $ANN "send:$BOB:react-to-me"
    annid=$(sed -n 's/^sent //p' "$tmp/ann7")
    rx ann8 "expect:reactions=$annid:🎉:30"
    run bob8 mx bob "expect:dm:body=react-to-me:30" "react:dm:seen:🎉"
    wait
    check "2 bob's m.reaction is ann's XEP-0444 reaction to her own message" hasid "$tmp/ann8" "reactions=" "$annid"
    # ann first: a new direct room, carol joins it
    bg annc xmpp $ANN "send:$CAROL:hello-carol" "expect:type=chat from=$CAROL.* body=hi-ann:60"
    run carol mx carol accept:30 history:invited "expect:invited:body=hello-carol:30" send:invited:hi-ann
    wait
    check "2 ann writes first to carol: the room is made, carol joins and reads it" has "$tmp/carol" "body=hello-carol"
    check "2 carol's answer reaches ann" has "$tmp/annc" "body=hi-ann"
    run carolc mx carol "state:invited:m.room.create"
    check "2 the room ann made is version 9, as upstream makes them" has "$tmp/carolc" '"room_version": "9"'
fi

# ---- 3. rooms
if want 3; then
    run lounge mx bob "create:lounge:The lounge topic" sendn:lounge:early:3
    ROOM="#lounge%synapse.test@$GW"
    bg annr xmpp $ANN "join:$ROOM/ann:20" "expect:presence from=$ROOM/bob:synapse.test.*affiliation=:30" \
        "expect:presence from=$ROOM/ann:another.test.*codes=110:30" \
        "count:type=groupchat from=$ROOM/bob:synapse.test.* body=early [0-9] delay:3:30" \
        "expect:type=groupchat .*subject=The lounge topic:30" \
        "gc:$ROOM:hi-room" "expect:type=groupchat from=$ROOM/bob:synapse.test.* body=room-reply:60" \
        sleep:6 "leave:$ROOM/ann" sleep:3
    sleep 8
    bg annr2 xmpp "ann@another.test" "secret-ann/two" "join:$ROOM/ann:0" \
        "expect:presence from=$ROOM/ann:another.test.*codes=110:30" \
        "expect:type=groupchat from=$ROOM/bob:synapse.test.* body=room-reply:60" "leave:$ROOM/ann" sleep:2
    run bobr mx bob "expect:lounge:membership=join state_key=@ann:another.test:30" \
        "expect:lounge:m.room.message from=@ann:another.test body=hi-room:30" sleep:3 send:lounge:room-reply \
        "expect:lounge:membership=leave state_key=@ann:another.test:60"
    wait
    check "3 ann joins #lounge:synapse.test and sees bob as a member" has "$tmp/annr" "from=$ROOM/bob:synapse.test"
    check "3 ann's own presence (110)" has "$tmp/annr" "codes=110"
    check "3 the last messages as MUC history" has "$tmp/annr" '^count 3$'
    check "3 the room's topic as the subject" has "$tmp/annr" "subject=The lounge topic"
    check "3 bob sees ann join" has "$tmp/bobr" "membership=join state_key=@ann:another.test"
    check "3 ann's groupchat message reaches the room" has "$tmp/bobr" "body=hi-room"
    check "3 bob's message reaches ann" has "$tmp/annr" "body=room-reply"
    check "3 ann's second resource in the room gets it too" has "$tmp/annr2" "body=room-reply"
    check "3 ann leaves: Synapse sees the leave" has "$tmp/bobr" "membership=leave state_key=@ann:another.test"
    # an invite from bob to a room of his
    rx anni "expect:invite=$BOB:30"
    run party mx bob create:party "invite:party:@ann:another.test"
    wait
    PARTY=$(sed -n 's/.* from=\([^ ]*\) .*invite=.*/\1/p' "$tmp/anni" | head -1)
    check "3 bob's invite reaches ann as a mediated MUC invite" test -n "$PARTY"
    bg annp xmpp $ANN "join:$PARTY/ann:0" "expect:presence from=$PARTY/ann:another.test.*codes=110:30" \
        "expect:type=groupchat .* body=party-on:60" sleep:2
    run bobp mx bob "expect:party:membership=join state_key=@ann:another.test:30" send:party:party-on
    wait
    check "3 ann joins the room she was invited to" has "$tmp/bobp" "membership=join"
    check "3 and reads it" has "$tmp/annp" "body=party-on"
fi

# ---- 4. a restart of ejabberd, with a direct chat and a room in use
if want 4; then
    rx annpre "expect:body=before-restart:30"
    run pre mx bob "send:dm:before-restart"
    wait
    if [ -n "${PARTY:-}" ]; then
        bg annkeep xmpp $ANN "join:$PARTY/ann:0" "expect:presence from=$PARTY/ann:another.test.*codes=110:30" sleep:60
        # AUDIT2-L L6: annp's session ended at the end of block 3 without a
        # leave: she is still a member (leave_timeout, ten minutes), and
        # annkeep's join is no new join
        run keepj mx bob "expect:party:membership=leave state_key=@ann:another.test:10"
        check "4 ann's ended session was no leave, her next join no new join (leave_timeout)" \
            sh -c "! grep -Eq '^m.room.member.*membership=(leave|join)' '$tmp/keepj'"
    fi
    # -t: without it compose on podman kills the container at once
    compose restart -t 30 ejabberd >/dev/null 2>&1
    for _ in $(seq 60); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    wait
    sleep 2
    rx annpost "expect:type=chat from=$BOB.* body=after-restart:30" "send:$BOB:ann-after-restart"
    run post mx bob "send:dm:after-restart"
    wait
    check "4 after a restart bob's direct chat still reaches ann" has "$tmp/annpost" "body=after-restart"
    run bobpost mx bob "expect:dm:body=ann-after-restart:30"
    check "4 and ann's answer goes into the same room" has "$tmp/bobpost" "body=ann-after-restart"
    if [ -n "${PARTY:-}" ]; then
        run gap mx bob send:party:party-gap "expect:party:membership=leave state_key=@ann:another.test:5"
        check "4 the restart is no leave of ann's from the room" sh -c "! grep -q '^m.room.member.*membership=leave' '$tmp/gap'"
        rx annp2 "join:$PARTY/ann:20" "expect:presence from=$PARTY/ann:another.test.*codes=110:30" \
            "expect:type=groupchat .* body=party-gap delay:30" "expect:type=groupchat .* body=party-on delay:30" \
            "expect:type=groupchat .* body=party-after:60" sleep:2
        run bobp2 mx bob send:party:party-after "expect:party:membership=join state_key=@ann:another.test:5"
        wait
        check "4 the room took bob's message while ann was away (her history has it)" has "$tmp/annp2" "body=party-gap"
        check "4 her history has bob's message from before the restart too (backfilled again)" \
            has "$tmp/annp2" "body=party-on delay"
        check "4 ann is back in the room with no new join" sh -c "! grep -q '^m.room.member.*membership=join' '$tmp/bobp2'"
        check "4 and the room goes on" has "$tmp/annp2" "body=party-after"
    fi
    # a crash: the container killed, no shutdown at all (what was saved is
    # what mnesia had on disk), right after ann joined the room again (annp2's
    # session ended: no leave, AUDIT2-L L6)
    if [ -n "${PARTY:-}" ]; then
        bg annhold xmpp $ANN "join:$PARTY/ann:0" "expect:presence from=$PARTY/ann:another.test.*codes=110:30" sleep:60
        run holdj mx bob "expect:party:membership=leave state_key=@ann:another.test:10"
        check "4 annp2's ended session was no leave either" \
            sh -c "! grep -Eq '^m.room.member.*membership=(leave|join)' '$tmp/holdj'"
    fi
    compose kill ejabberd >/dev/null 2>&1
    compose start ejabberd >/dev/null 2>&1
    for _ in $(seq 60); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    wait
    sleep 2
    rx annk "expect:type=chat from=$BOB.* body=after-kill:30"
    run kill mx bob "send:dm:after-kill"
    wait
    check "4 after a crash bob's direct chat still reaches ann" has "$tmp/annk" "body=after-kill"
    if [ -n "${PARTY:-}" ]; then
        rx annp3 "join:$PARTY/ann:20" "expect:presence from=$PARTY/ann:another.test.*codes=110:30" \
            "expect:type=groupchat .* body=party-crash:60" sleep:2
        run bobp3 mx bob send:party:party-crash "expect:party:membership=join state_key=@ann:another.test:5"
        wait
        check "4 the room ann joined just before the crash goes on, with ann still in it" \
            sh -c "grep -q 'body=party-crash' '$tmp/annp3' && ! grep -q '^m.room.member.*membership=join' '$tmp/bobp3'"
    fi
fi

# ---- 5. typing and read receipts
if want 5; then
    bg annt xmpp $ANN "expect:type=chat from=$BOB.* chatstate=composing:30" "composing:$BOB" sleep:2 "paused:$BOB" \
        "send:$BOB:read-me" "expect:displayed=:30" sleep:1
    run bobt mx bob sleep:3 typing:dm:on "expect:dm:typing users=@ann:another.test:30" \
        "expect:dm:body=read-me:30" read:dm:seen
    wait
    readid=$(sed -n 's/^sent \(x[0-9]*\)$/\1/p' "$tmp/annt" | tail -1)
    check "5 bob typing (m.typing) is ann's composing (XEP-0085)" has "$tmp/annt" "chatstate=composing"
    check "5 ann composing is bob's m.typing" has "$tmp/bobt" "typing users=@ann:another.test"
    check "5 bob's m.read is ann's displayed marker (XEP-0333) for her message" hasid "$tmp/annt" "displayed=" "$readid"
    rx annm "expect:body=mark-me:30" "displayed:$BOB:last-seen"
    run bobm mx bob send:dm:mark-me
    wait
    mev=$(sed -n 's/^sent //p' "$tmp/bobm")
    run bobrc mx bob "expect:dm:receipt $(re "$mev") @ann:another.test:30"
    check "5 ann's displayed marker is bob's m.read receipt" hasid "$tmp/bobrc" "receipt " "$mev"
fi

# ---- 6. spec conformance
if want 6; then
    run send fed PUT /_matrix/federation/v1/send/rig-empty-1 '{"origin":"synapse.test","origin_server_ts":1,"pdus":[],"edus":[]}'
    check "6 /send answers {\"pdus\": {}}" has "$tmp/send" '^200 \{"pdus":\{\}\}$'
    run dest2 fed GET /_matrix/federation/v1/query/directory?room_alias=%23x:another.test - - elsewhere.test
    check "6 a request signed for another destination is refused" has "$tmp/dest2" '^401 '
    run dir fed GET '/_matrix/federation/v1/query/directory?room_alias=%23x:another.test'
    check "6 /query/directory: no alias here, M_NOT_FOUND" has "$tmp/dir" '^404 .*M_NOT_FOUND'
    run dev fed GET /_matrix/federation/v1/user/devices/@ann:another.test
    check "6 /user/devices has the spec's shape, no made-up device" has "$tmp/dev" '^200 .*"devices":\[\].*"user_id":"@ann:another.test"'
    run unk fed GET /_matrix/federation/v1/no_such_endpoint
    check "6 an endpoint not served is M_UNRECOGNIZED" has "$tmp/unk" '^404 .*M_UNRECOGNIZED'
    # /state of bob's direct room at its latest event, as Synapse would ask
    dmroom=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mx-bob.json"))["rooms"]["dm"])' 2>/dev/null)
    run last mx bob send:dm:state-probe
    sev=$(sed -n 's/^sent //p' "$tmp/last")
    sleep 2
    run state fed GET "/_matrix/federation/v1/state/$dmroom?event_id=$sev"
    check "6 /state answers the room's state and auth chain" has "$tmp/state" '^200 .*"auth_chain":\[.*"pdus":\[.*m.room.create'
    run sids fed GET "/_matrix/federation/v1/state_ids/$dmroom?event_id=$sev"
    check "6 /state_ids too" has "$tmp/sids" '^200 .*"pdu_ids":\['
    # make_leave and send_leave: dave declines ann's invite
    bg annd xmpp $ANN "send:$DAVE:hello-dave" sleep:2
    run dave mx dave reject:30
    wait
    check "6 dave declines ann's invite: make_leave/send_leave through another.test" \
        logged 'send_leave: @dave:synapse.test left' .
    # soft failure: carol, kicked, has her server send a message that names
    # the room as it was before the kick
    run sf mx bob create:sf
    run sfc mx carol "join:#sf:synapse.test"
    SF="#sf%synapse.test@$GW"
    bg annsf xmpp $ANN "join:$SF/ann:0" "expect:presence from=$SF/ann:another.test.*codes=110:30" \
        "expect:type=groupchat .* body=sf-before:60" sleep:20 "dump:1"
    run sfj mx bob "expect:sf:membership=join state_key=@ann:another.test:30"
    run sfb mx carol send:sf:sf-before
    before=$(sed -n 's/^sent //p' "$tmp/sfb")
    run sfids mx bob ids:sf kick:sf:@carol:synapse.test
    sfroom=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mx-bob.json"))["rooms"]["sf"])' 2>/dev/null)
    sid() { sed -n "s/^id $1 $2 //p" "$tmp/sfids"; }
    sleep 3
    sfver=$(sed -n 's/^version //p' "$tmp/sfids")
    # (a room of version 12 names its create event in no auth_events)
    case $sfver in 12|org.matrix.hydra.11) create= ;; *) create="\"$(sid m.room.create -)\"," ;; esac
    run sfg fed pdu "$sfver" "$(printf '{"room_id":"%s","sender":"@carol:synapse.test","type":"m.room.message","content":{"msgtype":"m.text","body":"sf-ghost"},"depth":40,"prev_events":["%s"],"auth_events":[%s"%s","%s"],"origin":"synapse.test","origin_server_ts":%s}' \
        "$sfroom" "$before" "$create" "$(sid m.room.power_levels -)" "$(sid m.room.member @carol:synapse.test)" "$(date +%s000)")"
    wait
    check "6 soft failure: a message carol sends after her kick is taken (/send without error)" has "$tmp/sfg" '^200 \{"pdus":\{"[^"]+":\{\}\}\}$'
    check "6 and not shown on XMPP" sh -c "! grep -q 'body=sf-ghost' '$tmp/annsf' && grep -q 'body=sf-before' '$tmp/annsf'"

fi

# ---- 7. robustness
if want 7; then
    dmroom=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mx-bob.json"))["rooms"]["dm"])' 2>/dev/null)
    run bad fed PUT /_matrix/federation/v1/send/rig-bad-1 \
        "{\"origin\":\"synapse.test\",\"origin_server_ts\":1,\"pdus\":[{\"room_id\":\"$dmroom\",\"type\":\"m.room.message\"},{\"nonsense\":true},17],\"edus\":[{\"edu_type\":\"m.typing\"},5]}"
    check "7 a malformed PDU or EDU: an answer, no crash" has "$tmp/bad" '^200 \{"pdus":'
    run ver fed PUT '/_matrix/federation/v2/invite/!x:synapse.test/$y' \
        '{"event":{"content":{"membership":"invite"},"room_id":"!x:synapse.test","sender":"@bob:synapse.test","state_key":"@ann:another.test","type":"m.room.member"},"room_version":"99"}'
    check "7 an unknown room version: M_INCOMPATIBLE_ROOM_VERSION" has "$tmp/ver" '^400 .*M_INCOMPATIBLE_ROOM_VERSION'
    run large fed PUT /_matrix/federation/v1/send/rig-big-1 @pad:1200000
    check "7 a request over the size limit: M_TOO_LARGE" has "$tmp/large" '^413 '
    # a server that is not there, one whose certificate does not name it,
    # and one that takes the connection and never answers
    compose exec -T client sh -c 'nohup python3 -c "
import socket, time
s = socket.socket(socket.AF_INET6); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((\"::\", 8448)); s.listen(50); held = []
while True: held.append(s.accept())
" >/dev/null 2>&1 &'
    run nowhere xmpp $ANN "send:nobody%nowhere.test@$GW:into-the-void" "send:eve%badname.test@$GW:to-a-bad-cert" \
        "send:sloth%slow.test@$GW:hello-slow" sleep:1
    rx annalive "expect:body=still-alive:30"
    run alive mx bob send:dm:still-alive
    wait
    check "7 meanwhile the direct chat works (a slow server holds up none but its own)" has "$tmp/annalive" "body=still-alive"
    sleep 12
    rx annalive2 "expect:body=still-alive-2:30"
    run alive2 mx bob send:dm:still-alive-2
    wait
    check "7 after all that the direct chat still works" has "$tmp/annalive2" "body=still-alive-2"
    check "7 TLS: a server whose certificate does not carry its name is refused" \
        logged 'badname.test' 'hostname|tls_alert|bad_cert|handshake'
fi
