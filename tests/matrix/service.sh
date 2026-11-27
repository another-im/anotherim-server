# tests/matrix.sh's service block, sourced after scenarios.sh (its
# functions and variables: check, has, run, bg, compose, ctl, ANN, GW,
# tmp, want). A service user and its service room (mod_matrix_gw_service,
# README "Service users and service rooms"), as MUX's Megolm channels use
# them: tests/matrix/svc.py stands in for the MUX component on ejabberd's
# loopback component listener (mux.another.test, the image's service
# user @mux:another.test, run in ejabberd's network namespace) and makes
# #svc%another.test, sets its history visibility, turns encryption on
# and invites ann (XMPP, svc.py as a client) and svnio (synapse.test,
# matrix-nio with its encryption, mxe2e.py). Megolm-shaped events cross
# both ways and reach the component as <event/>; ann's session ends and
# the leave timeout (5 s here) passes: she is still a member; a restart:
# the members are kept, the component's self-ping fails, it joins again
# and its <history/> brings the encrypted events it missed; it kicks
# svnio, who sees the leave; a local account named mux is refused.
# MATRIX_ONLY=service runs it alone.

if want service; then
    set +e
    SVC_ROOM="#svc%another.test@$GW"
    SVC_FROM=svc.chan@mux.another.test/mux
    NIO=svnio%synapse.test@$GW
    NS_MM=https://ns.another.im/matrix-e2e/0
    megolm='{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"c2VuZGVya2V5","device_id":"ANNDEVICEX","session_id":"c2Vzc2lvbg","ciphertext":"Y2lwaGVydGV4dA"}'
    svc_secret=$(sed -n 's/^EJABBERD_MACRO_MUX_COMPONENT={[^:]*: {password: \([A-Za-z0-9]*\)}}$/\1/p' "$STATE/secrets.env")
    # svc ARGS...: svc.py as the component, in ejabberd's network namespace
    # (the component listener is on its loopback)
    svc() {
        "$ENGINE" run --rm --network "container:$(compose ps -q ejabberd)" \
            -v "$here/matrix:/rig:ro,z" -v "$here/xmpp-client.py:/rig-xmpp-client.py:ro,z" \
            "$CLIENT_IMAGE" python3 /rig/svc.py component mux.another.test "$svc_secret" "$SVC_FROM" "$@"
    }
    xs() { compose exec -T client python3 /rig/svc.py "$@"; }
    mxe() { compose exec -T client python3 /rig/mxe2e.py "$@"; }
    # a small leave timeout for this block, put back at its end
    compose exec -T -u root ejabberd sed -i 's/^    matrix_id_as_jid: false$/&\n    leave_timeout: 5/' \
        /opt/ejabberd/conf/ejabberd.yml && ctl reload_config >/dev/null

    # ---- the room, its two members, events both ways, a session's end
    # (ann online first: a Bind 2 session gets nothing kept offline)
    bg ann1 xs ann@another.test secret-ann/svc "expect:invite=:90" "join:$SVC_ROOM/ann:0" \
        "expect:presence from=$SVC_ROOM/ann:another.test .*codes=110:30" \
        "expect:type=groupchat from=$SVC_ROOM/svnio:synapse.test .* event=m.room.encrypted:120" \
        "gcevent:$SVC_ROOM:m.room.encrypted:$megolm" "expect:sent=:30"
    sleep 3
    bg svc1 svc "join:$SVC_ROOM/mux:0" "expect:presence from=$SVC_ROOM/mux:another.test .*codes=.*201:30" \
        "hv:$SVC_ROOM:joined" "form:$SVC_ROOM" "hv:$SVC_ROOM:world_readable" \
        "iq:$SVC_ROOM:set:<encryption xmlns='$NS_MM' algorithm='m.megolm.v1.aes-sha2'/>" \
        "ping:$SVC_ROOM/mux" \
        "invite:$SVC_ROOM:ann@another.test" "expect:presence from=$SVC_ROOM/ann:another.test :120" \
        "invite:$SVC_ROOM:$NIO" "expect:presence from=$SVC_ROOM/svnio:synapse.test :120" \
        "expect:type=groupchat from=$SVC_ROOM/svnio:synapse.test .* event=m.room.encrypted:120" \
        "expect:type=groupchat from=$SVC_ROOM/ann:another.test .* event=m.room.encrypted:120" \
        sleep:20 "iq:$SVC_ROOM:get:<room-info xmlns='$NS_MM'/>"
    bg nio1 mxe svnio accept:150 sleep:3 esend:invited:to-the-service "expect:invited:m.room.encrypted from=@ann:another.test:120" \
        "state:invited:m.room.history_visibility"
    wait
    check "service the component makes #svc%another.test by its join: 201, owner" \
        has "$tmp/svc1" "^presence from=$SVC_ROOM/mux:another.test affiliation=owner role=moderator .*codes=.*201"
    check "service the owner form takes history_visibility joined and reports it" \
        sh -c "grep -q '^iq result' '$tmp/svc1' && grep -q '^form result hv=joined$' '$tmp/svc1'"
    check "service a history_visibility the form does not offer: not-acceptable" has "$tmp/svc1" "^iq error not-acceptable"
    check "service the component's <encryption/>: the room is Megolm" \
        has "$tmp/svc1" "^iq result room-info .*encryption=m.megolm.v1.aes-sha2"
    check "service the self-ping of the joined component: result" has "$tmp/svc1" "^ping result"
    check "service the invites from the component reach ann (mediated, from mux.another.test)" \
        has "$tmp/ann1" "invite=mux.another.test"
    check "service svnio (Synapse, E2EE on) is invited and joins over federation" \
        has "$tmp/nio1" "^joined !"
    check "service the room's history visibility on Synapse is joined" \
        has "$tmp/nio1" '"history_visibility": "joined"'
    check "service svnio's Megolm event reaches the component as <event/> (groupchat)" \
        has "$tmp/svc1" "from=$SVC_ROOM/svnio:synapse.test .* event=m.room.encrypted"
    check "service and reaches ann" has "$tmp/ann1" "from=$SVC_ROOM/svnio:synapse.test .* event=m.room.encrypted"
    check "service ann's <event/> reaches the component and svnio's Synapse" \
        sh -c "grep -q 'from=$SVC_ROOM/ann:another.test .* event=m.room.encrypted' '$tmp/svc1' && grep -q '^m.room.encrypted from=@ann:another.test' '$tmp/nio1'"
    check "service ann's session ended, the leave timeout passed: she is still a member" \
        has "$tmp/svc1" "^iq result room-info .*member=@ann:another.test:join"

    # ---- a restart: members kept; the self-ping fails until the component
    # joins again, its history the encrypted events it missed
    t0=$(date +%s)
    compose restart -t 30 ejabberd >/dev/null 2>&1
    for _ in $(seq 60); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    sleep 3
    # (a node half started under memory pressure makes every check below
    # meaningless: lane ME's finding)
    restarted() {
        local _
        for _ in $(seq 30); do
            ctl status 2>/dev/null | grep -q 'is started' &&
                fed GET /_matrix/federation/v1/version 2>/dev/null | grep -q '^200' && return 0
            sleep 2
        done
        ctl status; fed GET /_matrix/federation/v1/version
        return 1
    }
    check "service ejabberd started again after the restart, the gateway answering" restarted
    run nio2 mxe svnio esend:invited:while-the-service-is-away
    away=$(sed -n 's/^sent //p' "$tmp/nio2")
    run ann2 xs ann@another.test secret-ann/svc "join:$SVC_ROOM/ann:0" \
        "expect:presence from=$SVC_ROOM/ann:another.test .*codes=110:30" \
        "gcevent:$SVC_ROOM:m.room.encrypted:$megolm" "expect:sent=:30"
    sleep 5
    # the history since the restart: what it missed
    run svc2 svc "ping:$SVC_ROOM/mux" "joinsince:$SVC_ROOM/mux:$(( $(date +%s) - t0 + 1 ))" \
        "expect:presence from=$SVC_ROOM/mux:another.test .*codes=110:30" \
        "expect:type=groupchat from=$SVC_ROOM/svnio:synapse.test id=$(re "$away") .*delay.* event=m.room.encrypted:30" \
        "expect:type=groupchat from=$SVC_ROOM/ann:another.test .*delay.* event=m.room.encrypted:30" \
        "ping:$SVC_ROOM/mux" "iq:$SVC_ROOM:get:<room-info xmlns='$NS_MM'/>" \
        "kick:$SVC_ROOM:svnio:synapse.test" \
        "expect:presence from=$SVC_ROOM/svnio:synapse.test type=unavailable .*codes=307:60"
    run nio3 mxe svnio "expect:invited:m.room.member from=@mux:another.test membership=leave state_key=@svnio:synapse.test:60"
    check "service after the restart the component's self-ping: not-acceptable" \
        sh -c "head -1 '$tmp/svc2' | grep -q '^ping error not-acceptable'"
    check "service its join again: no new join (110, no 201)" \
        sh -c "grep '^presence from=$SVC_ROOM/mux:another.test' '$tmp/svc2' | grep -v 201 | grep -q 'codes=110'"
    check "service its <history/> brings svnio's encrypted event it missed (by its id), as <event/>" \
        hasid "$tmp/svc2" "^message type=groupchat from=$SVC_ROOM/svnio:synapse.test id=" "$away"
    check "service and ann's" has "$tmp/svc2" "^message type=groupchat from=$SVC_ROOM/ann:another.test .*delay.* event=m.room.encrypted"
    check "service then the self-ping: result" has "$tmp/svc2" "^ping result"
    check "service the members kept across the restart" \
        has "$tmp/svc2" "^iq result room-info .*member=@ann:another.test:join member=@mux:another.test:join member=@svnio:synapse.test:join"
    check "service the component kicks svnio (role none): 307" has "$tmp/svc2" "type=unavailable .*codes=307"
    check "service svnio's Synapse sees the kick by @mux:another.test" \
        has "$tmp/nio3" "membership=leave state_key=@svnio:synapse.test"

    # ---- a local account named like the service user
    ctl register mux another.test secret-mux >/dev/null
    run mux1 xs mux@another.test secret-mux "join:#taken%another.test@$GW/mux:0" \
        "expect:presence from=#taken%another.test@$GW/mux type=error error=.*forbidden:30"
    check "service a local account named mux is refused by the gateway: forbidden" \
        has "$tmp/mux1" "type=error error=.*forbidden"
    ctl unregister mux another.test >/dev/null

    compose exec -T -u root ejabberd sed -i '/^    leave_timeout: 5$/d' /opt/ejabberd/conf/ejabberd.yml &&
        ctl reload_config >/dev/null
fi
