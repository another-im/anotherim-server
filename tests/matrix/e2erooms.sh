# tests/matrix.sh's end-to-end rooms block, sourced after scenarios.sh (its
# functions and variables: check, has, run, bg, rx, compose, ANN, GW, tmp,
# want). Room events cross the fork as the https://ns.another.im/megolm/0 <event/>
# (mod_matrix_gw_event.erl, README "End-to-end room events"): gwen on
# synapse.test has end-to-end encryption on (mxe2e.py, matrix-nio's Megolm;
# ann has no device keys here, so her room key goes to no device of ann's
# and the gateway carries the ciphertext only); ann on XMPP (xmppe2e.py)
# sends Megolm-shaped JSON the gateway cannot read either. MATRIX_ONLY=e2e
# runs it alone.

if want e2e; then
    set +e
    GWEN=gwen%synapse.test@$GW
    ENC="#enc%synapse.test@$GW"
    mxe() { compose exec -T client python3 /rig/mxe2e.py "$@"; }
    xme() { compose exec -T client python3 /rig/xmppe2e.py "$@"; }
    NS=https://ns.another.im/megolm/0
    megolm='{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"c2VuZGVya2V5","device_id":"ANNDEVICEX","session_id":"c2Vzc2lvbg","ciphertext":"Y2lwaGVydGV4dA"}'

    # ---- a direct chat gwen makes encrypted
    bg ann1 xme $ANN "expect:type=chat from=$GWEN.* event=m.room.encrypted .*eme=$NS evid=\\\$.* json:90" \
        "event:$GWEN:m.room.encrypted:$megolm" "expect:sent=\\\$:30" \
        "iq:$GWEN:get:<room-info xmlns='$NS'/>" \
        "expect:from=$GWEN.* event=m.room.redaction .*retract=:60" \
        "iq:$GWEN:set:<redact xmlns='$NS' event='{sent}' reason='rig'/>" \
        "send:$GWEN:plain-into-encrypted" "expect:type=error from=$GWEN.* not-encrypted:30" \
        "iq:$GWEN:set:<encryption xmlns='$NS' algorithm='m.other'/>"
    sleep 3
    run gwen1 mxe gwen encdm:@ann:another.test "expect:dm:membership=join state_key=@ann:another.test:60" \
        esend:dm:secret-hello "expect:dm:m.room.encrypted from=@ann:another.test:60" mark:annev \
        sleep:2 redact:dm:last "expect:dm:m.room.redaction from=@ann:another.test redacts=:60" \
        sleep:2 get:dm:annev "state:dm:m.room.encryption"
    wait
    check "e2e gwen's Megolm event in her encrypted direct chat reaches ann as <event/> with EME" \
        has "$tmp/ann1" "event=m.room.encrypted .*eme=$NS evid=\\$.* json"
    check "e2e ann's <event type='m.room.encrypted'/> is gwen's m.room.encrypted from ann" \
        has "$tmp/gwen1" "^m.room.encrypted from=@ann:another.test"
    check "e2e ann gets <sent/> with the event id of her event" has "$tmp/ann1" "sent=\\$"
    check "e2e <room-info/>: encrypted, Megolm, the rotation, both members joined" \
        has "$tmp/ann1" "^iq result room-info .*encryption=m.megolm.v1.aes-sha2 .*rotation_period_ms=604800000.* member=@ann:another.test:join member=@gwen:synapse.test:join"
    check "e2e gwen's redaction reaches ann as the redaction <event/> and an XEP-0424 retraction" \
        has "$tmp/ann1" "event=m.room.redaction .*retract="
    check "e2e ann's <redact/> is answered <sent/>" has "$tmp/ann1" "^iq result sent event=\\$"
    check "e2e ann's <redact/> is an m.room.redaction gwen's Synapse has" has "$tmp/gwen1" "^m.room.redaction from=@ann:another.test redacts=\\$"
    check "e2e the redacted event is pruned as Synapse serves it" has "$tmp/gwen1" "^event m.room.encrypted content=\\{\\}"
    check "e2e a plain body into the encrypted chat: not-acceptable + <not-encrypted/>" \
        has "$tmp/ann1" "type=error .*error=.*not-acceptable.* not-encrypted$"
    check "e2e <encryption/> under another algorithm: not-acceptable" has "$tmp/ann1" "^iq error not-acceptable"

    # ---- a direct chat ann makes: <encryption/> first, then her event
    bg ann2 xme $ANN "iq:$GW:get:<event-id xmlns='$NS' id='nothing-sent-so'/>" \
        "iq:hugo%synapse.test@$GW:get:<room-info xmlns='$NS'/>" \
        "iq:hugo%synapse.test@$GW:set:<encryption xmlns='$NS' algorithm='m.megolm.v1.aes-sha2'/>" \
        "event:hugo%synapse.test@$GW:m.room.encrypted:$megolm" "expect:sent=\\\$:30"
    run hugo1 mxe hugo accept:60 "state:invited:m.room.encryption" "expect:invited:m.room.encrypted from=@ann:another.test:60"
    wait
    check "e2e <event-id/> of an id never sent: item-not-found" has "$tmp/ann2" "^iq error item-not-found"
    check "e2e <room-info/> of a chat not made yet: item-not-found" sh -c "grep -c '^iq error item-not-found' '$tmp/ann2' | grep -q 2"
    check "e2e <encryption/> makes the chat, encrypted: its room-info" has "$tmp/ann2" "^iq result room-info .*encryption=m.megolm.v1.aes-sha2"
    check "e2e hugo joins it encrypted (m.room.encryption) and reads ann's event" has "$tmp/hugo1" "^m.room.encrypted from=@ann:another.test"
    check "e2e the room ann made carries m.room.encryption" has "$tmp/hugo1" '^state m.room.encryption .*"algorithm": "m.megolm.v1.aes-sha2"'

    # ---- a room: #enc:synapse.test, encrypted from its start
    run gwenr mxe gwen enccreate:enc
    bg ann3 xme $ANN "join:$ENC/ann:0" "expect:presence from=$ENC/ann:another.test.*codes=110:30" \
        "expect:type=groupchat from=$ENC/gwen:synapse.test.* event=m.room.encrypted .*eme=$NS evid=\\\$.* json:90" \
        "gcevent:$ENC:m.room.encrypted:$megolm" "expect:sent=\\\$:30" \
        "iq:$ENC:get:<room-info xmlns='$NS'/>" \
        "iq:{idjid}@$GW:get:<room-info xmlns='$NS'/>" \
        "iq:!nosuchroom%synapse.test@$GW:get:<room-info xmlns='$NS'/>" \
        "expect:type=groupchat from=$ENC/gwen:synapse.test.* event=m.room.redaction .*retract=:60" \
        "iq:$ENC:set:<redact xmlns='$NS' event='{sent}'/>" \
        "gc:$ENC:plain-into-room" "expect:type=error from=$ENC.* not-encrypted:30" \
        sleep:2 "leave:$ENC/ann" sleep:2
    run gwen2 mxe gwen "expect:enc:membership=join state_key=@ann:another.test:60" esend:enc:room-secret \
        "expect:enc:m.room.encrypted from=@ann:another.test:60" sleep:2 redact:enc:last \
        "expect:enc:m.room.redaction from=@ann:another.test redacts=:60"
    wait
    check "e2e room: gwen's Megolm event reaches ann as groupchat <event/> with EME" \
        has "$tmp/ann3" "type=groupchat from=$ENC/gwen:synapse.test.* event=m.room.encrypted .*eme=$NS"
    check "e2e room: ann's groupchat <event/> is gwen's m.room.encrypted, and <sent/> to ann" \
        sh -c "grep -q '^m.room.encrypted from=@ann:another.test' '$tmp/gwen2' && grep -q 'sent=\\$' '$tmp/ann3'"
    check "e2e room: <room-info/> (not direct, encrypted, both joined)" \
        has "$tmp/ann3" "^iq result room-info .*direct=0 .*encryption=m.megolm.v1.aes-sha2 .*member=@ann:another.test:join member=@gwen:synapse.test:join"
    # a room is also !opaque%srv@G, its id as it is (the device's form, M6's
    # find): the same answer as to its alias; an unknown one is answered too
    check "e2e room: <room-info/> to the room's !id JID answers as to its #alias JID" \
        sh -c "[ \$(grep -c '^iq result room-info .*direct=0 .*encryption=m.megolm.v1.aes-sha2' '$tmp/ann3') = 2 ]"
    check "e2e room: <room-info/> to a room the gateway does not have: item-not-found" \
        has "$tmp/ann3" "^iq error item-not-found"
    check "e2e room: gwen's redaction reaches ann with its retraction" has "$tmp/ann3" "event=m.room.redaction .*retract=\\$"
    check "e2e room: ann's <redact/> is gwen's m.room.redaction from ann" has "$tmp/gwen2" "^m.room.redaction from=@ann:another.test"
    check "e2e room: a plain groupchat body: not-acceptable + <not-encrypted/>" \
        has "$tmp/ann3" "type=error .*error=.*not-acceptable.* not-encrypted$"
fi
