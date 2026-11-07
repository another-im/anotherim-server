# tests/matrix.sh's hostile-server block (fedauth), sourced last (the
# functions and variables of scenarios.sh: check, has, run, rx, want, re,
# compose, ctl, fed, mx, xmpp, ANN, tmp). fed.py stands in for a server
# that does what Synapse never would (AUDIT-A's findings fixed on
# fix/matrix-audit-1): requests under origins with no key, invites the
# gateway must refuse, a PDU of bob's whose content was changed after it
# was signed, a flood of one-time-key claims. Last, because the claim flood
# spends synapse.test's claims for a minute. MATRIX_ONLY=fedauth runs it
# alone (it needs bob's direct chat with ann, which it makes when missing).

if want fedauth; then
    set +e
    s2s_size() { ctl mnesia_table_info matrix_s2s 2>/dev/null | grep -o '{size,[0-9]*}' | tr -dc 0-9; }
    dmroom=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mx-bob.json"))["rooms"]["dm"])' 2>/dev/null)
    if [ -z "$dmroom" ]; then
        bg fa0 xmpp $ANN "expect:body=fa-hello:60" sleep:2
        sleep 3
        run fa0b mx bob dm:@ann:another.test send:dm:fa-hello "expect:dm:membership=join state_key=@ann:another.test:60"
        wait
        dmroom=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mx-bob.json"))["rooms"]["dm"])' 2>/dev/null)
    fi

    # A4: requests under origins nobody holds a key of leave no connection
    before=$(s2s_size)
    for i in 1 2 3 4 5; do
        run fa4$i fed GET /_matrix/federation/v1/user/devices/@ann:another.test - "fa$i-$$.invalid"
    done
    check "fedauth A4 requests under five origins with no key are refused" \
        sh -c "cat $tmp/fa41 $tmp/fa42 $tmp/fa43 $tmp/fa44 $tmp/fa45 | grep -c '^401 ' | grep -qx 5"
    sleep 2
    after=$(s2s_size)
    check "fedauth A4 and leave no connection behind (matrix_s2s ${before:-?} -> ${after:-?})" \
        test -n "$before" -a "$before" = "$after"
    run fa4ok fed GET /_matrix/federation/v1/user/devices/@ann:another.test
    check "fedauth A4 synapse.test itself still verifies" has "$tmp/fa4ok" '^200 '

    # A5: /v2/invite takes only an invite of a user here, from the origin's
    # user, and no direct invite naming a room the gateway has
    inv() {   # inv ROOM STATE_KEY SENDER TYPE CONTENT
        fed PUT "/_matrix/federation/v2/invite/$1/\$fa-$RANDOM" \
            "$(printf '{"event":{"content":%s,"room_id":"%s","sender":"%s","state_key":"%s","type":"%s","origin_server_ts":1,"depth":1,"prev_events":[],"auth_events":[]},"room_version":"10"}' \
                "$5" "$1" "$3" "$2" "$4")"
    }
    run fa5a inv '!fa:synapse.test' @nobody:another.test @mallory:synapse.test m.room.member '{"membership":"invite","is_direct":true}'
    check "fedauth A5 an invite of a user who is not here: 404" has "$tmp/fa5a" '^404 .*M_NOT_FOUND'
    run fa5b inv '!fa:synapse.test' @ann:another.test @mallory:synapse.test m.room.message '{"membership":"invite"}'
    check "fedauth A5 an invite that is no membership event: 400" has "$tmp/fa5b" '^400 '
    run fa5c inv '!fa:synapse.test' @ann:another.test @mallory:elsewhere.test m.room.member '{"membership":"invite"}'
    check "fedauth A5 an invite from another server's user: 403" has "$tmp/fa5c" '^403 '
    run fa5d inv "$dmroom" @ann:another.test @mallory:synapse.test m.room.member '{"membership":"invite","is_direct":true}'
    check "fedauth A5 a direct invite naming ann's chat with bob: 403, the room not taken over" has "$tmp/fa5d" '^403 '
    check "fedauth A5 the gateway says why" logged 'invite from synapse.test' 'room is known here'

    # A24: no account enumeration through /user/devices
    run fa24 fed GET /_matrix/federation/v1/user/devices/@nobody:another.test
    check "fedauth A24 /user/devices of a user who is not here looks like one without devices" \
        has "$tmp/fa24" '^200 .*"devices":\[\]'

    # A3: one of bob's messages with its content changed after Synapse's
    # signature, sent before (and instead of) the real one; and a message
    # as signed, which comes through
    run faids mx bob send:dm:fa-anchor ids:dm
    anchor=$(sed -n 's/^sent //p' "$tmp/faids")
    faid() { sed -n "s/^id $1 $2 //p" "$tmp/faids"; }
    faver=$(sed -n 's/^version //p' "$tmp/faids")
    case $faver in 12|org.matrix.hydra.11) facreate= ;; *) facreate="\"$(faid m.room.create -)\"," ;; esac
    pdu() {   # pdu BODY TS
        printf '{"room_id":"%s","sender":"@bob:synapse.test","type":"m.room.message","content":{"msgtype":"m.text","body":"%s"},"depth":900,"prev_events":["%s"],"auth_events":[%s"%s","%s"],"origin":"synapse.test","origin_server_ts":%s}' \
            "$dmroom" "$1" "$anchor" "$facreate" "$(faid m.room.power_levels -)" "$(faid m.room.member @bob:synapse.test)" "$2"
    }
    rx fa3x "expect:body=fa-genuine-$$:60" sleep:6
    now=$(date +%s000)
    run fa3f fed pdu-forged "$faver" "$(pdu fa-signed-$$ "$now")" "fa-forged-$$"
    run fa3g fed pdu "$faver" "$(pdu fa-genuine-$$ "$((now + 1))")"
    wait
    check "fedauth A3 the forged PDU is taken (the spec keeps it redacted)" has "$tmp/fa3f" '^200 \{"pdus":\{"[^"]+":\{\}\}\}$'
    check "fedauth A3 ann never sees the forged words" sh -c "! grep -q 'fa-forged-$$' '$tmp/fa3x'"
    check "fedauth A3 nor the signed ones the forger replaced" sh -c "! grep -q 'fa-signed-$$' '$tmp/fa3x'"
    check "fedauth A3 a PDU as signed comes through" has "$tmp/fa3x" "body=fa-genuine-$$"

    # AUDIT2 S1, S2 (fix/matrix-audit2-sec): a PDU naming a sender of a
    # server that is neither the origin nor in the room fetches no key of
    # it; a PDU whose prev_events is no list is an error of its own and the
    # chat goes on
    pdu2() {   # pdu2 SENDER PREV BODY TS
        printf '{"room_id":"%s","sender":"%s","type":"m.room.message","content":{"msgtype":"m.text","body":"%s"},"depth":901,"prev_events":%s,"auth_events":[%s"%s","%s"],"origin":"synapse.test","origin_server_ts":%s}' \
            "$dmroom" "$1" "$3" "$2" "$facreate" "$(faid m.room.power_levels -)" "$(faid m.room.member @bob:synapse.test)" "$4"
    }
    before=$(s2s_size)
    now=$(date +%s000)
    run fas1 fed pdu "$faver" "$(pdu2 @x:fa-s1-$$.invalid "[\"$anchor\"]" fa-s1-$$ "$now")"
    sleep 2
    after=$(s2s_size)
    check "fedauth S1 a PDU of a sender of a server not in the room: an error of its own" \
        has "$tmp/fas1" '^200 \{"pdus":\{"[^"]+":\{"error"'
    check "fedauth S1 and no connection to that server (matrix_s2s ${before:-?} -> ${after:-?})" \
        test -n "$before" -a "$before" = "$after"
    rx fas2x "expect:body=fa-s2-after-$$:60" sleep:6
    run fas2 fed pdu "$faver" "$(pdu2 @bob:synapse.test '"x"' fa-s2-$$ "$((now + 1))")"
    run fas2b fed pdu "$faver" "$(pdu2 @bob:synapse.test "[\"$anchor\"]" fa-s2-after-$$ "$((now + 2))")"
    wait
    check "fedauth S2 prev_events not a list: an error of its own" has "$tmp/fas2" '^200 \{"pdus":\{"[^"]+":\{"error"'
    check "fedauth S2 and the chat goes on" has "$tmp/fas2x" "body=fa-s2-after-$$"
    # AUDIT2 S17: a /send_join or /send_leave member event of the wrong
    # types answers M_BAD_JSON (the handler crashed into a 500 before)
    for ep in send_join send_leave; do
        run fa17$ep fed PUT "/_matrix/federation/v2/$ep/$dmroom/\$fa17-$ep" \
            "$(printf '{"content":{"membership":"%s"},"room_id":"%s","sender":17,"state_key":17,"type":"m.room.member","origin_server_ts":"x","depth":1,"prev_events":[],"auth_events":[]}' \
                "$(case $ep in send_join) echo join ;; *) echo leave ;; esac)" "$dmroom")"
        check "fedauth S17 /$ep of a member event with a number for its sender: 400 M_BAD_JSON" \
            has "$tmp/fa17$ep" '^400 .*M_BAD_JSON'
    done

    # A6: at most 100 one-time keys of our devices claimed a minute by one
    # server (a device that is not there costs one too: nothing is drained).
    # 210 claims: whatever minute they straddle, at most 200 are answered
    run fa6 fed times 210 POST /_matrix/federation/v1/user/keys/claim \
        '{"one_time_keys":{"@ann:another.test":{"FANODEVICE":"signed_curve25519"}}}'
    check "fedauth A6 210 claims in a row: the first answered" sh -c "head -1 '$tmp/fa6' | grep -q '^200 '"
    check "fedauth A6 past 100 a minute: M_LIMIT_EXCEEDED" grep -q '^429 .*M_LIMIT_EXCEEDED' "$tmp/fa6"
    check "fedauth A6 and no more than 100 a minute taken" sh -c "test \$(grep -c '^200 ' '$tmp/fa6') -le 200 -a \$(grep -c '^429 ' '$tmp/fa6') -ge 10"
fi
