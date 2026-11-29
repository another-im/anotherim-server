# tests/matrix.sh's Matrix 1:1 calls block, sourced after scenarios.sh (its
# functions and variables: check, has, run, bg, compose, ANN, GW, tmp, want).
# The calls cross the fork as the https://ns.another.im/megolm/0 <event/> of a
# direct chat (mod_matrix_gw_call.erl and mod_matrix_gw_event.erl, README
# "Matrix calls"); the gateway
# reads none of their JSON, so the events here carry a call's fields and no
# real SDP. Matrix users erin and frank (mxcall.py), ann on XMPP
# (xmppcall.py). MATRIX_ONLY=calls runs it alone.

if want calls; then
    set +e
    ERIN=erin%synapse.test@$GW
    FRANK=frank%synapse.test@$GW
    mxc() { compose exec -T client python3 /rig/mxcall.py "$@"; }
    xmc() { compose exec -T client python3 /rig/xmppcall.py "$@"; }
    sdp='v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
    call() {    # call ID PARTY [FIELDS]: a call event's content
        printf '{"call_id":"%s","party_id":"%s","version":"1"%s}' "$1" "$2" "${3:+,$3}"
    }

    # erin calls ann: her direct chat, then the invite
    bg ann1 xmc $ANN "expect:type=chat from=$ERIN.* body=hello-ann:30" \
        "expect:from=$ERIN.* event=m.call.invite call_id=ec1 sender=@erin:synapse.test:30" \
        "event:$ERIN:m.call.answer:$(call ec1 annparty "\"answer\":{\"type\":\"answer\",\"sdp\":\"$sdp\"}")" \
        "event:$ERIN:m.call.candidates:$(call ec1 annparty '"candidates":[{"candidate":"candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host","sdpMid":"0","sdpMLineIndex":0},{"candidate":""}]')" \
        "expect:from=$ERIN.* event=m.call.select_answer call_id=ec1:30" \
        "expect:from=$ERIN.* event=m.call.hangup call_id=ec1:30"
    sleep 3
    run erin1 mxc erin dm:@ann:another.test send:dm:hello-ann \
        "expect:dm:membership=join state_key=@ann:another.test:30" \
        "event:dm:m.call.invite:$(call ec1 erinparty "\"lifetime\":60000,\"offer\":{\"type\":\"offer\",\"sdp\":\"$sdp\"}")" \
        "expect:dm:m.call.answer from=@ann:another.test call_id=ec1:30" \
        "expect:dm:m.call.candidates from=@ann:another.test call_id=ec1:30" \
        "event:dm:m.call.select_answer:$(call ec1 erinparty '"selected_party_id":"annparty"')" \
        sleep:2 "event:dm:m.call.hangup:$(call ec1 erinparty '"reason":"user_hangup"')"
    wait
    check "calls erin's m.call.invite in her direct chat reaches ann as the gateway's <event/>" \
        has "$tmp/ann1" "event=m.call.invite call_id=ec1 sender=@erin:synapse.test"
    check "calls ann's m.call.answer reaches erin's room as hers" has "$tmp/erin1" "^m.call.answer from=@ann:another.test call_id=ec1"
    check "calls ann's m.call.candidates reach erin's room" has "$tmp/erin1" "^m.call.candidates from=@ann:another.test call_id=ec1"
    check "calls erin's select_answer and hangup reach ann" has "$tmp/ann1" "event=m.call.hangup call_id=ec1"
    check "calls ann's own events are not echoed to her" sh -c "! grep -q 'sender=@ann:another.test' '$tmp/ann1'"

    # ann calls frank first: the direct room is made by the invite, frank
    # joins and finds it there; his reject comes back to ann
    bg ann2 xmc $ANN "event:$FRANK:m.call.invite:$(call ac1 annparty "\"lifetime\":60000,\"offer\":{\"type\":\"offer\",\"sdp\":\"$sdp\"}")" \
        "expect:from=$FRANK.* event=m.call.reject call_id=ac1:60"
    run frank1 mxc frank accept:30 history:invited "expect:invited:m.call.invite from=@ann:another.test call_id=ac1:30" \
        "event:invited:m.call.reject:$(call ac1 frankparty)"
    wait
    check "calls ann's invite to frank makes the direct room, frank reads the invite there" \
        has "$tmp/frank1" "^m.call.invite from=@ann:another.test call_id=ac1"
    check "calls frank's m.call.reject reaches ann" has "$tmp/ann2" "event=m.call.reject call_id=ac1"

    # what the gateway refuses
    run ann3 xmc $ANN "event:$ERIN:m.room.member:{\"membership\":\"join\"}" "expect:type=error from=$ERIN.* error=not-acceptable:15" \
        "event:$ERIN:m.call.hangup:not json" "expect:type=error from=$ERIN.* error=bad-request:15"
    check "calls a state <event/> (m.room.member) is refused with not-acceptable" has "$tmp/ann3" "error=not-acceptable"
    check "calls content that is not a JSON object is refused with bad-request" has "$tmp/ann3" "error=bad-request"
fi
