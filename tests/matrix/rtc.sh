# tests/matrix.sh's MatrixRTC block (MATRIX_ONLY=rtc, which also brings up
# tests/compose.matrixrtc.yaml's services and runs rtc-setup.sh), sourced
# last (scenarios.sh's functions and variables: check, has, run, bg, re,
# want, compose, ctl, GW, tmp). Element Call's calls through the gateway,
# matrixrtc-design-1.3.md section 7: vera's REAL libtacky device
# (device.tcl in the device-media container: the integ/1.3 tree,
# RTC_TACKY_SRC, on its webrtc backend with libwebrtc's dummy audio and
# synthetic camera) against mxrtc.py's headless Element Call participants
# rita, sam (and sam's second device) on synapse.test, all on the rig's
# LiveKit SFU behind lk-jwt-service (rtc.test); nora's device in the
# device-nortc container is the same tree as a WITH_MATRIXRTC=0 build has it.
#
# Scenarios (the design's numbering; RTC_ONLY="1 3" runs those alone, each
# doing the setup the later ones need):
#  1  discovery: the feature in the device's caps and the gateway's disco,
#     <transports/> with the rig's focus and format
#  2  OpenID: <openid/>; lk-jwt-service takes the token (validated at the
#     gateway's /openid/userinfo) for a JWT naming vera's device; a bad one 401
#  3  DM, Matrix side starts: rita's membership and ring ring vera's device
#     (<Invited>), it joins; media both ways, each decrypting the other's
#     frames; keys only over Olm; the SFU's own view (a participant with the
#     operator's JWT and no key) decodes none of rita's pattern; no key in
#     the clear in ejabberd's log (debug level: every stanza)
#  4  DM, the device starts: sam rings, joins, media both ways; the device
#     leaves: sam sees the leave, the gateway holds no delayed event of it
#  5  dead man's switch: the device dies mid-call; the gateway sends its
#     leave within the delay (8 s) + 2 s of slack after its last restart
#  6  expiry: the device's membership with a short `expires` is sent again
#     before it runs out; <room-state/> answers what Synapse's /state holds
#  7  rotation: three members in a room; sam leaves; vera's device makes key
#     index 1 and sends it to rita only, rita still decodes vera's frames
#  8  generation B (sticky events): pending, 1.3.x
#  9  forgery: a membership under another user's state key is stored and
#     not forwarded; a key claiming another device, and one in the clear,
#     are dropped by the device
# 10  limits: 121 state sends at once (60 a clock minute), 11 delayed events
# 11  legacy coexistence: an m.call.invite still rings `calls`; a MatrixRTC
#     call in the same DM wins; sam's second (plain) DM with vera reaches
#     the device without error, a call in the clear in it ignored
# 12  resume: the SFU restarted mid-call, the device comes back in the
#     call and media flows again
# 13  slot encryption (generation B): pending, 1.3.x
# 14  push mapping of a ring: pending (mod_apush's harness)
# 16  two SFUs (Element Call's multi_sfu): rita publishes on rtc.test, sam on
#     the second SFU rtc2.test, both subscribe on each other's; vera's device
#     follows the oldest member (rita) and names that focus; rita and sam
#     decode vera, vera decodes rita; vera decoding sam on the second SFU
#     needs one connection per SFU (checked; RTC_MULTI_SFU=0, a device with
#     one connection, has it pending); with it, the call's controls cover
#     the second SFU too (libtacky 1.3.0-rc11): sam speaking there is in
#     <AudioLevels>, set_deafen and set_listen stop his sound there (and
#     bring it back), his screen there is <ScreenShare> but not received
#     until watched (watch_stream), and its stop ends the watch
# 15  a build without MatrixRTC: no feature in caps, no <state/> forwarded
#     to it, <room-state/> feature-not-implemented, groupcall start
#     {TACKY NOT_BUILT matrixrtc}, a legacy call still rings, the library
#     names no matrixrtc

if [ "${RTC:-0}" = 1 ]; then
    set +e
    NS=https://ns.another.im/matrix-rtc/0
    VERA=@vera:another.test
    RITA=rita%synapse.test@$GW
    SAM=sam%synapse.test@$GW
    TOM=tom%synapse.test@$GW
    RITAM=@rita:synapse.test
    SAMM=@sam:synapse.test
    T_MEMBER=org.matrix.msc3401.call.member
    dv() { compose exec -T device-media tclsh9.0 /rig/device.tcl "$@" 2>&1 | grep -v "^Error: executing"; }
    dn() { compose exec -T device-nortc tclsh9.0 /rig/device.tcl "$@" 2>&1 | grep -v "^Error: executing"; }
    mr() { compose exec -T mxrtc python3 /rig/mxrtc.py "$@" 2>&1 | grep -v "^Error: executing"; }
    # rhttp METHOD URL [JSON]: `STATUS BODY` from the mxrtc container (rig CA trusted)
    rhttp() {
        compose exec -T mxrtc python3 -c '
import json, sys, urllib.request, urllib.error
m, u = sys.argv[1], sys.argv[2]
d = sys.argv[3].encode() if len(sys.argv) > 3 else None
r = urllib.request.Request(u, data=d, method=m, headers={"Content-Type": "application/json"})
try:
    with urllib.request.urlopen(r, timeout=30) as a: print(a.status, a.read().decode())
except urllib.error.HTTPError as e: print(e.code, e.read().decode())
except Exception as e: print("000", e)' "$@"
    }
    sc() { [ -z "${RTC_ONLY:-}" ] || [[ " $RTC_ONLY " == *" $1 "* ]]; }
    ck() { local n=$1; shift; sc "$n" && check "rtc $n $1" "${@:2}"; }
    pending() { sc "$1" && echo "pend  rtc $1 $2"; }
    val() { sed -n "$2" "$1" | head -1; }
    # decoded FILE N: the device's rtcmedia line says N or more decoded frames
    decoded() { local n; n=$(sed -n 's/^rtcmedia incoming=\([0-9]*\) .*/\1/p' "$1" | tail -1); [ -n "$n" ] && [ "$n" -ge "$2" ]; }
    # lacks FILE REGEX MUST: as device.sh's
    lacks() { has "$1" "$3" && ! grep -Ev '^(timeout |  seen: )' "$1" | grep -Eq -- "$2"; }
    last_rtc=${RTC_ONLY:+$(printf '%s\n' $RTC_ONLY | sort -n | tail -1)}
    upto() { [ -z "$last_rtc" ] || [ "$1" -le "$last_rtc" ]; }
    # the ejabberd log since a mark
    elog() { compose exec -T ejabberd sh -c 'cat /opt/ejabberd/logs/ejabberd.log' 2>/dev/null; }

    for u in vera nora; do ctl register "$u" "$DOMAIN" "secret-$u" >/dev/null 2>&1; done
    compose exec -T device-media sh -c 'rm -rf /scratch/*' >/dev/null 2>&1
    compose exec -T device-nortc sh -c 'rm -rf /scratch/*' >/dev/null 2>&1
    run r0 mr rita up
    run s0 mr sam up
    run t0 mr tom up
    run v0 dv vera1 up:120
    vdev=$(val "$tmp/v0" 's/^up device=\([A-Z0-9]*\) .*/\1/p')
    check "rtc vera's device (MatrixRTC built, webrtc backend) registers its Matrix device" test -n "$vdev"

    # ---- 1. discovery
    run v1 dv vera1 sleep:3 rtccaps "rtc_iq:get:gw:<transports xmlns='$NS'/>"
    ck 1 "the device advertises https://ns.another.im/matrix-rtc/0 in its caps" has "$tmp/v1" '^rtccaps own=1 '
    ck 1 "the gateway's disco#info carries it (the device's view)" has "$tmp/v1" '^rtccaps .* gw=1 '
    ck 1 "<transports/> names the rig's focus (livekit, https://rtc.test)" \
        has "$tmp/v1" "^iq ok <transports .*<transport (livekit_service_url=.https://rtc.test. type=.livekit.|type=.livekit. livekit_service_url=.https://rtc.test.)"
    ck 1 "<transports/> says the write format (auto)" has "$tmp/v1" "^iq ok <transports [^>]*format=.auto."

    # ---- 2. OpenID
    if upto 2; then
    run v2 dv vera1 "rtc_iq:get:gw:<openid xmlns='$NS'/>"
    otok=$(val "$tmp/v2" "s/.*access_token=.\([^'\"]*\).*/\1/p")
    ck 2 "<openid/> answers a token for another.test, Bearer, an hour" \
        has "$tmp/v2" "^iq ok <openid .*matrix_server_name=.another.test."
    run h2a rhttp GET "https://another.test:8448/_matrix/federation/v1/openid/userinfo?access_token=$otok"
    ck 2 "the gateway's /openid/userinfo names vera for it" has "$tmp/h2a" "^200 .*\"sub\": *\"$VERA\""
    run h2b rhttp GET "https://another.test:8448/_matrix/federation/v1/openid/userinfo?access_token=not-a-token"
    ck 2 "and a token it never made is 401 M_UNKNOWN_TOKEN" has "$tmp/h2b" '^401 .*M_UNKNOWN_TOKEN'
    run h2c rhttp POST https://rtc.test/sfu/get \
        "{\"room\":\"!rig:synapse.test\",\"openid_token\":{\"access_token\":\"$otok\",\"token_type\":\"Bearer\",\"matrix_server_name\":\"another.test\",\"expires_in\":3600},\"device_id\":\"$vdev\"}"
    jwt=$(sed -n 's/.*"jwt": *"\([^"]*\)".*/\1/p' "$tmp/h2c" | head -1)
    claims=$(python3 -c 'import sys, base64; p = sys.argv[1].split(".")[1]; print(base64.urlsafe_b64decode(p + "=" * (-len(p) % 4)).decode())' "$jwt" 2>/dev/null | tr -d ' ')
    ck 2 "lk-jwt-service takes it (the userinfo check at the gateway) and answers the SFU and a JWT" \
        has "$tmp/h2c" '^200 .*"url": *"wss://livekit.test"'
    ck 2 "the JWT's identity is vera's device (<mxid>:<device>), with publish rights" \
        sh -c "printf '%s' '$claims' | grep -q '\"sub\":\"$VERA:$vdev\"' && printf '%s' '$claims' | grep -q '\"canPublish\":true'"
    run h2d rhttp POST https://rtc.test/sfu/get \
        "{\"room\":\"!rig:synapse.test\",\"openid_token\":{\"access_token\":\"bad\",\"token_type\":\"Bearer\",\"matrix_server_name\":\"another.test\",\"expires_in\":3600},\"device_id\":\"$vdev\"}"
    ck 2 "a bad token gets no JWT" sh -c "! grep -q '^200' '$tmp/h2d' && grep -q '^[45]' '$tmp/h2d'"
    fi

    # ---- 3. DM, the Matrix side starts
    if upto 3; then
    ctl set_loglevel debug >/dev/null 2>&1
    run r3 mr rita "dm:$VERA" "joined:dm:$VERA:90"
    ck 3 "rita's encrypted DM with vera: the gateway joins her" has "$tmp/r3" "^joined .* $VERA"
    run r3b mr rita start:dm:video
    ck 3 "rita starts a call (membership, delayed leave, ring, JWT, SFU)" has "$tmp/r3b" '^start joined '
    run v3 dv vera1 "rtc_ev:Invited:jid=$(re "$RITA"):60"
    ck 3 "rita's ring rings vera's device (groupcall <Invited>)" has "$tmp/v3" '^gc Invited '
    run v3b dv vera1 "rtc_join:$RITA" "rtc_ev:Joined:jid=$(re "$RITA"):60"
    ck 3 "the device joins: groupcall <Joined>, kind matrixrtc" has "$tmp/v3b" '^gc Joined .*kind=matrixrtc'
    run r3c mr rita "expect:dm:^member from=$VERA:60" "media:90:^$VERA:$vdev\$:30" keys ourkey
    ck 3 "vera's device's membership reaches rita through the gateway" has "$tmp/r3c" "^member from=$VERA "
    ck 3 "rita decodes vera's device's video (30 frames, E2EE ok)" has "$tmp/r3c" "^media from=$VERA:$vdev video=[0-9]+ .*e2ee=ok"
    ck 3 "vera's key came to rita over Olm, claiming the Olm-authenticated device" \
        has "$tmp/r3c" "^key from=$VERA device=$vdev index=0 .* claimed=$vdev "
    ck 3 "it reads as Element Call 0.29 reads it (matrix-js-sdk's reader: media_key)" \
        has "$tmp/r3c" "^key from=$VERA device=$vdev index=0 .* via=media_key "
    ck 3 "and as Element Call before media_key reads it (js-sdk <= v44: keys an object)" \
        has "$tmp/r3c" "^key from=$VERA device=$vdev index=0 .* v44=ok "
    ck 3 "the key written in unpadded standard base64" has "$tmp/r3c" "^key from=$VERA device=$vdev index=0 .* pad=0 alpha=(std|either) "
    run v3c dv vera1 "rtc_media:$RITA:60:30" "rtc_state:$RITA"
    ck 3 "vera's device decodes rita's video (30 frames through its cryptor)" decoded "$tmp/v3c" 30
    ck 3 "the call's state shows rita encrypted" has "$tmp/v3c" "^rtcpeer jid=$(re "$RITA") .*encrypted=1"
    run r3d mr rita "spy:dm:10" peers
    ck 3 "the SFU's own view (operator JWT, no key) decodes none of rita's test pattern" \
        has "$tmp/r3d" '^spy video=[0-9]+ pattern=0 publications=[1-9]'
    vkey=$(val "$tmp/r3c" "s/^key from=$VERA .* key=\([^ ]*\)$/\1/p")
    rkey=$(val "$tmp/r3c" 's/^ourkey .* key=\([^ ]*\)$/\1/p')
    elog > "$tmp/elog3"
    ck 3 "neither key is anywhere in ejabberd's debug log (Olm ciphertext only)" \
        sh -c "[ -n '$vkey' ] && [ -n '$rkey' ] && [ -s '$tmp/elog3' ] && ! grep -qF -e '$vkey' -e '$rkey' '$tmp/elog3'"
    ck 3 "no OpenID token either (the device's <openid/> and lk-jwt-service's userinfo query, redacted)" \
        sh -c "grep -q 'access_token' '$tmp/elog3' && ! grep -Eq \"access_token(=|='|\\\": *\\\")[A-Za-z0-9_-]{16}\" '$tmp/elog3'"
    ctl set_loglevel info >/dev/null 2>&1
    run r3e mr rita leave:dm
    run v3e dv vera1 "rtc_leave:$RITA" "rtc_ev:Left:jid=$(re "$RITA"):30"
    fi

    # ---- 4. DM, the device starts
    if upto 4; then
    run v4 dv vera1 "send:$SAM:hello-sam-rtc"
    run s4 mr sam accept:90
    run v4b dv vera1 sleep:3 "rtc_start:$SAM" "rtc_ev:Joined:jid=$(re "$SAM"):60"
    ck 4 "the device starts a call in its DM with sam (groupcall start, <Joined>)" has "$tmp/v4b" '^gc Joined '
    run s4b mr sam "expect:invited:^member from=$VERA:60" "expect:invited:^ring from=$VERA .*notification_type=ring:30" \
        join:invited:video "media:90:^$VERA:$vdev\$:30"
    ck 4 "sam sees vera's membership" has "$tmp/s4b" "^member from=$VERA "
    ck 4 "and her ring (m.rtc.notification, ring, relating to it)" has "$tmp/s4b" "^ring from=$VERA .*relates=[\$]"
    ck 4 "sam joins and decodes vera's video" has "$tmp/s4b" "^media from=$VERA:$vdev .*e2ee=ok"
    run v4c dv vera1 "rtc_media:$SAM:60:30"
    ck 4 "vera's device decodes sam's video" decoded "$tmp/v4c" 30
    run s4f mr sam flush:invited
    run v4d dv vera1 "rtc_leave:$SAM" "rtc_ev:Left:jid=$(re "$SAM"):30" sleep:2 "rtc_iq:get:gw:<delayed xmlns='$NS'/>"
    run s4d mr sam "expect:invited:^leave from=$VERA:30"
    ck 4 "the device leaves: sam sees vera's leave" has "$tmp/s4d" "^leave from=$VERA "
    ck 4 "and the gateway holds no delayed event of hers (cancelled)" \
        sh -c "grep -q '^iq ok <delayed' '$tmp/v4d' && ! grep -q '<item' '$tmp/v4d'"
    run s4e mr sam leave:invited
    fi

    # ---- 5. the dead man's switch (rita's key here as Element Call before media_key wrote
    # it, in URL-safe base64: the device reads both)
    if upto 5; then
    tl5=$(compose exec -T device-media sh -c 'wc -l < /scratch/vera1/tacky.log' 2>/dev/null)
    run r5 mr rita keyshape:v44 keyb64:url join:dm:video
    run v5 dv vera1 "rtc_join:$RITA" "rtc_ev:Joined:jid=$(re "$RITA"):60" "rtc_media:$RITA:60:10"
    compose exec -T device-media sh -c "tail -n +$(( ${tl5:-0} + 1 )) /scratch/vera1/tacky.log" > "$tmp/vlog5" 2>/dev/null
    ck 5 "rita's key in js-sdk v44's shape (keys an object) and URL-safe base64 is taken" \
        grep -q "call key 0 of $RITAM [A-Z0-9]* taken" "$tmp/vlog5"
    ck 5 "and vera's device decodes rita's frames under it" decoded "$tmp/v5" 10
    run r5b mr rita "expect:dm:^member from=$VERA:60"
    ck 5 "vera's device is in rita's call again" has "$tmp/r5b" "^member from=$VERA "
    run r5f mr rita flush:dm
    t0=$(date +%s)
    run v5c dv vera1 crash
    run r5c mr rita "expect:dm:^leave from=$VERA:40"
    t1=$(date +%s)
    ck 5 "the device dies: the gateway sends its delayed leave (rita sees it)" has "$tmp/r5c" "^leave from=$VERA "
    ck 5 "within the delay (8 s) and the slack (+5 s for the rig's polling) after the death" \
        sh -c "[ $((t1 - t0)) -le 15 ]"
    run v5d dv vera1 up:120
    run r5d mr rita leave:dm keyshape:current keyb64:std
    fi

    # ---- 6. expiry and room state
    if upto 6; then
    run r6f mr rita flush:dm
    run v6 dv vera1 rtc_knob:EXPIRES_MS:30000 "rtc_join:$RITA" "rtc_ev:Joined:jid=$(re "$RITA"):60"
    run r6 mr rita "expect:dm:^member from=$VERA .*expires=30000:60" "expect:dm:^member from=$VERA .*expires=30000:45"
    ck 6 "vera's membership with expires 30 s is sent again before it runs out" \
        sh -c "[ \$(grep -c '^member from=$VERA .*expires=30000' '$tmp/r6') -ge 2 ]"
    run r6b mr rita "state:dm:$T_MEMBER"
    run v6b dv vera1 "rtc_iq:get:$RITA:<room-state xmlns='$NS' type='$T_MEMBER'/>"
    ck 6 "<room-state/> answers the room's call memberships" has "$tmp/v6b" '^iq ok <room-state'
    ck 6 "every call membership Synapse's /state holds is in it, by event id" sh -c "
        ids=\$(sed -n 's/^state .* id=\\([^ ]*\\)\$/\\1/p' '$tmp/r6b')
        [ -n \"\$ids\" ] || exit 1
        for id in \$ids; do grep -qF \"\$id\" '$tmp/v6b' || exit 1; done"
    run v6c dv vera1 rtc_knob:EXPIRES_MS:14400000 "rtc_leave:$RITA" "rtc_ev:Left:jid=$(re "$RITA"):30"
    fi

    # ---- 7. rotation, three members in a room
    if upto 7; then
    run r7 mr rita room:rotroom "invite:rotroom:$VERA" "invite:rotroom:$SAMM"
    run s7 mr sam accept:60
    run v7 dv vera1 invites:90
    ck 7 "vera's device joins rita's room (a MUC on the gateway)" has "$tmp/v7" '^invited '
    run r7b mr rita "joined:rotroom:$VERA:60" start:rotroom:video
    run s7b mr sam join:invited:video
    run v7b dv vera1 sleep:3 rtc_join:room "rtc_ev:Joined:.*:60"
    ck 7 "the device joins the room's call" has "$tmp/v7b" '^gc Joined '
    run r7c mr rita "media:90:^$VERA:$vdev\$:30" "media:60:^$SAMM:.*:30"
    run s7c mr sam "media:90:^$VERA:$vdev\$:30"
    ck 7 "rita decodes vera's device" has "$tmp/r7c" "^media from=$VERA:$vdev .*e2ee=ok"
    ck 7 "sam decodes vera's device" has "$tmp/s7c" "^media from=$VERA:$vdev .*e2ee=ok"
    run r7f mr rita flush:rotroom
    run s7d mr sam leave:invited
    run v7d dv vera1 sleep:8
    run r7d mr rita keys "media:30:^$VERA:$vdev\$:1" sleep:5 peers
    run s7e mr sam keys
    ck 7 "sam leaves: vera's device makes key index 1 and sends it to rita over Olm" \
        has "$tmp/r7d" "^key from=$VERA device=$vdev index=1 "
    ck 7 "sam, gone, never gets it" lacks "$tmp/s7e" "^key from=$VERA device=$vdev index=[1-9]" "^key from=$VERA device=$vdev index=0 "
    ck 7 "rita still decodes vera's frames after the switch (E2EE ok)" \
        sh -c "a=\$(sed -n 's/^media from=$VERA:$vdev video=\([0-9]*\) .*/\1/p' '$tmp/r7d' | head -1); b=\$(sed -n 's/^media from=$VERA:$vdev video=\([0-9]*\) .*e2ee=ok.*/\1/p' '$tmp/r7d' | tail -1); [ -n \"\$a\" ] && [ -n \"\$b\" ] && [ \"\$b\" -gt \"\$a\" ]"
    run v7e dv vera1 rtc_leave:room
    run r7e mr rita leave:rotroom
    fi

    # ---- 8. generation B
    pending 8 "generation B (sticky m.rtc.member + m.rtc.slot): the gateway's sticky carry and the device's B write are 1.3.x"

    # ---- 9. forgery
    if upto 9; then
    forged0=$(ctl matrix_gw_rtc_status "$DOMAIN" 2>/dev/null | awk '$1 == "forged" { print $2 }')
    run r9 mr rita "forge:dm:_${SAMM}_FORGEDDEV"
    fev=$(val "$tmp/r9" 's/^forge 200 \(.*\)$/\1/p')
    ck 9 "rita writes a membership under sam's state key (stable rooms allow it)" test -n "$fev"
    run v9 dv vera1 sleep:8 "rtc_state:$RITA"
    ck 9 "the gateway does not forward it: no sam in the device's call state" lacks "$tmp/v9" "sam" '^rtcstate '
    forged1=$(ctl matrix_gw_rtc_status "$DOMAIN" 2>/dev/null | awk '$1 == "forged" { print $2 }')
    ck 9 "the audit counter of forgeries goes up (matrix_gw_rtc_status forged ${forged0:-0} -> ${forged1:-?})" \
        sh -c "[ -n '$forged1' ] && [ '$forged1' -gt '${forged0:-0}' ]"
    ck 9 "and the gateway logs it (the owner check at the edge)" logged 'Matrix gateway RTC forged' "$(re "$RITAM")"
    run r9b mr rita join:dm:video
    run v9b dv vera1 "rtc_join:$RITA" "rtc_ev:Joined:jid=$(re "$RITA"):60" sleep:3
    run r9c mr rita "badkey:dm:$VERA:$vdev" "clearkey:dm:$VERA:$vdev"
    run v9c dv vera1 sleep:8
    compose exec -T device-media sh -c 'cat /scratch/vera1/tacky.log' > "$tmp/vlog9" 2>/dev/null
    ck 9 "a key claiming another device (FORGED) is dropped by the device" \
        grep -q "call key from $RITAM claiming device FORGED .* dropped" "$tmp/vlog9"
    bad=$(val "$tmp/r9c" 's/^clearkey sent key=\(.*\)$/\1/p')
    ck 9 "a key in the clear is never taken (not in the device's log as taken)" \
        sh -c "! grep -q 'call key 7 of $RITAM' '$tmp/vlog9'"
    run v9d dv vera1 "rtc_leave:$RITA"
    run r9d mr rita leave:dm
    fi

    # ---- 11. legacy coexistence (before the limits: those leave the user rate-limited a minute);
    # tom, whose only DM with vera this is (in sam's second, plain DM with vera a call in the
    # clear is ignored: the chat is encrypted, checked first with sam)
    if sc 11; then
    run r11 mr tom "plaindm:$VERA" "joined:plaindm:$VERA:90"
    sdp='v=0\r\no=- 3 3 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:rita\r\na=ice-pwd:ritapwdritapwdritapwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\n'
    # bug C: sam's second DM with vera (plain, after the encrypted one vera made in 4) comes to the
    # same chat. Sam, not rita: with two DMs of one pair the gateway sends the device's writes to the
    # newer room, so rita's calls of 12 would no longer meet vera's membership.
    if sc 4; then
    tlc=$(compose exec -T device-media sh -c 'wc -l < /scratch/vera1/tacky.log' 2>/dev/null)
    run r11x mr sam "plaindm:$VERA" "joined:plaindm:$VERA:90" \
        "event:plaindm:m.call.invite:{\"call_id\":\"samplain1\",\"party_id\":\"samparty\",\"version\":\"1\",\"lifetime\":60000,\"invitee\":\"$VERA\",\"offer\":{\"type\":\"offer\",\"sdp\":\"$sdp\"}}"
    run v11x dv vera1 sleep:8
    compose exec -T device-media sh -c "tail -n +$(( ${tlc:-0} + 1 )) /scratch/vera1/tacky.log" > "$tmp/vlog11x" 2>/dev/null
    ck 11 "sam's second DM with vera (plain, after the encrypted one) reaches the device with no background error" \
        sh -c "grep -q 'joined ' '$tmp/r11x' && [ -s '$tmp/vlog11x' ] && ! grep -q 'not known in dictionary' '$tmp/vlog11x'"
    ck 11 "a call in the clear in it is ignored, the chat being encrypted (a gateway cannot forge one)" \
        grep -q 'a call event in the clear in the encrypted' "$tmp/vlog11x"
    fi
    run r11b mr tom "event:plaindm:m.call.invite:{\"call_id\":\"tomlegacy1\",\"party_id\":\"ritaparty\",\"version\":\"1\",\"lifetime\":60000,\"invitee\":\"$VERA\",\"offer\":{\"type\":\"offer\",\"sdp\":\"$sdp\"}}"
    run v11 dv vera1 "callev:Incoming:60"
    ck 11 "a legacy m.call.invite still rings the device's calls module" has "$tmp/v11" '^callev Incoming sid=tomlegacy1'
    # The first call rings, the second is turned away (matrixrtc.tcl Crossing): the peer's
    # MatrixRTC ring while its legacy call rings here is declined (MSC4310) and the legacy
    # call rings on; tom then hangs his legacy call up.
    run r11c mr tom flush:plaindm start:plaindm:video
    run v11b dv vera1 "rtc_ev:Warning:jid=$(re "$TOM").*code=call-crossed:60" sleep:3 "callev:Ended:2"
    ck 11 "a MatrixRTC call in the same DM while the legacy call rings is turned away (groupcall <Warning> call-crossed)" \
        has "$tmp/v11b" '^gc Warning .*code=call-crossed'
    ck 11 "and the legacy call rings on (not ended by it)" lacks "$tmp/v11b" '^callev Ended sid=tomlegacy1' '^gc Warning '
    run r11d mr tom "expect:plaindm:^org.matrix.msc4310.rtc.decline from=$VERA:30"
    ck 11 "tom's ring is answered with MSC4310's decline" has "$tmp/r11d" '^org.matrix.msc4310.rtc.decline from='
    run r11e mr tom leave:plaindm "event:plaindm:m.call.hangup:{\"call_id\":\"tomlegacy1\",\"party_id\":\"ritaparty\",\"version\":\"1\",\"reason\":\"user_hangup\"}"
    run v11c dv vera1 "callev:Ended:30"
    ck 11 "tom hangs the legacy call up: it ends on the device" has "$tmp/v11c" '^callev Ended sid=tomlegacy1'
    fi

    # ---- 12. resume
    if sc 12; then
    run r12 mr rita join:dm:video
    run v12 dv vera1 "rtc_join:$RITA" "rtc_ev:Joined:jid=$(re "$RITA"):60" "rtc_media:$RITA:60:30"
    before=$(val "$tmp/v12" 's/^rtcmedia incoming=\([0-9]*\) .*/\1/p')
    tl0=$(compose exec -T device-media sh -c 'wc -l < /scratch/vera1/tacky.log' 2>/dev/null)
    compose restart -t 2 livekit >/dev/null 2>&1
    sleep 5
    run v12b dv vera1 sleep:20 "rtc_state:$RITA" "rtc_media:$RITA:90:30"
    run r12b mr rita "media:90:^$VERA:$vdev\$:1" sleep:10 peers
    ck 12 "the SFU restarted: vera's device is still in the call (not <Left>)" \
        sh -c "grep -q '^rtcstate phase=live' '$tmp/v12b'"
    ck 12 "and decodes rita's frames again" decoded "$tmp/v12b" 30
    compose exec -T device-media sh -c "tail -n +$(( ${tl0:-0} + 1 )) /scratch/vera1/tacky.log" > "$tmp/vlog12" 2>/dev/null
    ck 12 "after the full reconnect the device fetched a new JWT" \
        grep -q "a token for $(re "$RITA")" "$tmp/vlog12"
    run v12c dv vera1 "rtc_leave:$RITA"
    run r12c mr rita leave:dm
    fi

    # ---- 16. two SFUs: sam publishes on the second (multi_sfu, as Element Call 0.28+)
    if sc 16; then
    run r16 mr rita flush:dm room:mroom "invite:mroom:$VERA" "invite:mroom:$SAMM"
    run s16 mr sam focus:https://rtc2.test accept:60
    run v16 dv vera1 invites:90
    ck 16 "vera's device joins rita's second room" has "$tmp/v16" '^invited '
    run r16b mr rita "joined:mroom:$VERA:60" "joined:mroom:$SAMM:60" start:mroom:video
    run s16b mr sam join:invited:video sleep:3 subs
    ck 16 "sam publishes on the second SFU and subscribes on rita's (rtc.test)" \
        has "$tmp/s16b" '^sub room=.* focus=https://rtc.test state=connected'
    run v16b dv vera1 sleep:3 rtc_join:room "rtc_ev:Joined:jid=!:60" "rtc_media:room:60:30" sleep:5 rtc_state:room
    ck 16 "vera's device's call is on wss://livekit.test (its gateway's focus, rita's too)" \
        has "$tmp/v16b" '^rtcstate phase=live .*focus=wss://livekit.test'
    ck 16 "vera's device decodes rita's frames there" decoded "$tmp/v16b" 30
    run r16c mr rita subs "media:90:^$VERA:$vdev\$:30" "media:90:^$SAMM:.*:30"
    run s16c mr sam "media:90:^$VERA:$vdev\$:30" "media:90:^$RITAM:.*:30"
    ck 16 "rita subscribes on the second SFU and decodes sam there (the rig's second SFU)" \
        sh -c "grep -q '^sub room=.* focus=https://rtc2.test state=connected' '$tmp/r16c' && grep -Eq '^media from=$SAMM:.* e2ee=ok' '$tmp/r16c'"
    ck 16 "rita decodes vera's device (our membership names rita's focus)" has "$tmp/r16c" "^media from=$VERA:$vdev .*e2ee=ok"
    ck 16 "sam, on the second SFU, decodes vera's device on rita's" has "$tmp/s16c" "^media from=$VERA:$vdev .*e2ee=ok"
    if [ "${RTC_MULTI_SFU:-1}" = 1 ]; then
        run v16c dv vera1 "rtc_subs:room:90:30"
        ck 16 "vera's device subscribes on sam's SFU too and decodes sam there (one connection per SFU)" \
            has "$tmp/v16c" '^rtcsub focus=https://rtc2.test incoming=([3-9][0-9]|[1-9][0-9][0-9]+) '
        # the call's controls at the second SFU: rtc_rx's counts at rtc2 (sam's
        # audio alone there once his camera is off: about 50 packets a second)
        rx2() { sed -n "s|^rtcrx conn=https://rtc2.test.* $2=\([0-9-]*\) .*|\1|p" "$1" | tail -1; }
        rx2ge() { local v; v=$(rx2 "$1" "$2"); [ -n "$v" ] && [ "$v" -ge "$3" ]; }
        rx2lt() { local v; v=$(rx2 "$1" "$2"); [ -n "$v" ] && [ "$v" -lt "$3" ]; }
        SAMRE=$(re "$SAMM")
        run v16f dv vera1 "rtc_levels:room:60:^$SAMRE\$"
        ck 16 "sam speaking at the second SFU shows as speaking (<AudioLevels>)" \
            has "$tmp/v16f" "^rtclevel nick=$SAMRE level=(0\.[0-9]*[1-9]|1)"
        run s16f mr sam camera:invited:off
        run v16g dv vera1 sleep:3 rtc_rx:room:5
        ck 16 "sam's camera off: his sound alone comes from the second SFU" \
            sh -c "$(declare -f rx2 rx2ge); rx2ge '$tmp/v16g' rx 100 && [ \"\$(rx2 '$tmp/v16g' frames)\" = 0 ]"
        run v16h dv vera1 rtc_deafen:room:1 sleep:3 rtc_rx:room:5 rtc_state:room
        ck 16 "deafened: nothing more from the second SFU, the state deafened and muted" \
            sh -c "$(declare -f rx2 rx2lt); rx2lt '$tmp/v16h' rx 15 && grep -q '^rtcstate .*deafened=1 muted=1' '$tmp/v16h'"
        run v16i dv vera1 rtc_deafen:room:0 sleep:3 rtc_rx:room:5 rtc_state:room
        ck 16 "undeafened: sam's sound from the second SFU again, unmuted" \
            sh -c "$(declare -f rx2 rx2ge); rx2ge '$tmp/v16i' rx 100 && grep -q '^rtcstate .*deafened=0 muted=0' '$tmp/v16i'"
        run v16j dv vera1 "rtc_listen:room:^$SAMRE\$:0" sleep:3 rtc_rx:room:5 rtc_state:room
        ck 16 "sam muted for us alone (set_listen): nothing from the second SFU, listen_off names him" \
            sh -c "$(declare -f rx2 rx2lt); rx2lt '$tmp/v16j' rx 15 && grep -q '^rtcstate .*listen_off=$SAMRE|' '$tmp/v16j'"
        run v16k dv vera1 "rtc_listen:room:^$SAMRE\$:1" sleep:3 rtc_rx:room:5
        ck 16 "and heard again" sh -c "$(declare -f rx2 rx2ge); rx2ge '$tmp/v16k' rx 100"
        run s16g mr sam screen:invited:on
        run v16l dv vera1 "rtc_ev:ScreenShare:nick=$SAMRE .*enabled=1:30" sleep:3 rtc_rx:room:5 rtc_state:room
        ck 16 "sam's screen at the second SFU is told (<ScreenShare>)" has "$tmp/v16l" "^gc ScreenShare .*nick=$SAMRE .*enabled=1"
        ck 16 "and not received until watched: no frames from the second SFU, his row's screen empty" \
            sh -c "$(declare -f rx2); [ \"\$(rx2 '$tmp/v16l' frames)\" = 0 ] && grep -q '^rtcpeer jid=[^ ]*sam.* screen=0 watching=0' '$tmp/v16l'"
        run v16m dv vera1 "rtc_watch:room:$SAMM:1" "rtc_ev:StreamWatch:nick=$SAMRE .*watching=1:90" rtc_rx:room:5 rtc_state:room \
            rtc_sess:room:screens,streams,track_src,track_ids,gated,watch,sharing,screen_sids,subs.held,subs.sub_sdp
        ck 16 "watched: <StreamWatch> 1, its frames from the second SFU, his row's screen" \
            sh -c "$(declare -f rx2 rx2ge); grep -q '^gc StreamWatch .*watching=1' '$tmp/v16m' && rx2ge '$tmp/v16m' frames 5 && grep -q '^rtcpeer jid=[^ ]*sam.* screen=1 watching=1' '$tmp/v16m'"
        run s16h mr sam screen:invited:off
        run v16n dv vera1 "rtc_ev:StreamWatch:nick=$SAMRE .*watching=0:30" "rtc_ev:ScreenShare:nick=$SAMRE .*enabled=0:30"
        ck 16 "the share stopped ends the watch (<StreamWatch> 0, <ScreenShare> off)" \
            sh -c "grep -q '^gc StreamWatch .*watching=0' '$tmp/v16n' && grep -q '^gc ScreenShare .*enabled=0' '$tmp/v16n'"
    else
        sc 16 && echo "note  rtc 16 one SFU connection: vera's view of sam: $(grep '^rtcpeer jid=[^ ]*sam' "$tmp/v16b" | head -1)"
        pending 16 "vera decoding sam on the second SFU: one connection per SFU (RTC_MULTI_SFU=1)"
    fi
    run v16e dv vera1 rtc_leave:room
    run s16e mr sam leave:invited focus:default
    run r16e mr rita leave:mroom
    fi

    # ---- 10. limits (last of the device's: its user is rate-limited a minute after)
    if sc 10; then
    # The gateway counts per clock minute (a fixed window): a burst that crosses a minute's end
    # may pass up to 120, so 121 sends always meet the limit, and 60 a window at most go.
    run v10 dv vera1 "rtc_iqn:121:set:$RITA:<send xmlns='$NS' type='$T_MEMBER' state_key='_${VERA}_$vdev'>{}</send>"
    ck 10 "121 state sends at once: 60 a minute go (one or two minutes' worth)" \
        sh -c "n=\$(sed -n 's/^iqn ok=\([0-9]*\) .*/\1/p' '$tmp/v10' | head -1); [ -n \"\$n\" ] && [ \"\$n\" -ge 50 ] && [ \"\$n\" -le 120 ]"
    ck 10 "the rest are resource-constraint <limit name='state'/>" has "$tmp/v10" 'resource-constraint/limit/state=[1-9][0-9]*'
    sleep 61
    run v10b dv vera1 "rtc_iqn:11:set:$RITA:<send xmlns='$NS' type='$T_MEMBER' state_key='_${VERA}_$vdev' delay_ms='3600000'>{}</send>"
    ck 10 "ten delayed events are taken" has "$tmp/v10b" '^iqn ok=10 '
    ck 10 "the eleventh is resource-constraint <limit name='delayed'/>" has "$tmp/v10b" 'resource-constraint/limit/delayed=1'
    for id in $(val "$tmp/v10b" 's/.* ids=\(.*\)$/\1/p' | tr , ' '); do
        dv vera1 "rtc_iq:set:gw:<delayed xmlns='$NS' id='$id' action='cancel'/>" >/dev/null
    done
    fi

    # ---- 13, 14
    pending 13 "an encrypted room's slot without per-member encryption (generation B): 1.3.x"
    pending 14 "a ring's push mapping (mod_apush's harness): not in this rig"

    # ---- 15. a build without MatrixRTC
    if sc 15; then
    run n15 dn nora1 up:120 sleep:3 rtccaps
    ndev=$(val "$tmp/n15" 's/^up device=\([A-Z0-9]*\) .*/\1/p')
    ck 15 "nora's device (no MatrixRTC) registers its Matrix device" test -n "$ndev"
    ck 15 "its caps lack https://ns.another.im/matrix-rtc/0" has "$tmp/n15" '^rtccaps own=0 '
    ck 15 "the library names no matrixrtc among its protocols" lacks "$tmp/n15" 'protocols=.*matrixrtc' '^rtccaps '
    ctl set_loglevel debug >/dev/null 2>&1
    run r15 mr rita "dm:@nora:another.test" "joined:dm:@nora:another.test:90" start:dm:video sleep:5
    elog > "$tmp/elog15"
    ctl set_loglevel info >/dev/null 2>&1
    ck 15 "rita's membership in their DM is stored, no <state/> goes to nora's resource" \
        sh -c "grep -q 'start joined' '$tmp/r15' && ! grep -E \"to=.nora@another.test[^']*'\" '$tmp/elog15' | grep -q \"$NS\""
    run n15b dn nora1 "rtc_iq:get:$RITA:<room-state xmlns='$NS' type='$T_MEMBER'/>" "gcstart:$RITA"
    ck 15 "<room-state/> from it is feature-not-implemented" has "$tmp/n15b" '^iq error feature-not-implemented'
    ck 15 "groupcall start on the Matrix chat is {TACKY NOT_BUILT matrixrtc}" has "$tmp/n15b" '^gcstart error TACKY NOT_BUILT matrixrtc'
    run r15x mr rita leave:dm
    run r15b mr tom up "plaindm:@nora:another.test" "joined:plaindm:@nora:another.test:90" \
        "event:plaindm:m.call.invite:{\"call_id\":\"ritanora1\",\"party_id\":\"ritaparty\",\"version\":\"1\",\"lifetime\":60000,\"invitee\":\"@nora:another.test\",\"offer\":{\"type\":\"offer\",\"sdp\":\"v=0\\\\r\\\\n\"}}"
    run n15c dn nora1 "callev:Incoming:60"
    ck 15 "a legacy m.call.invite still rings it" has "$tmp/n15c" '^callev Incoming sid=ritanora1'
    fi

    if [ "$fail" != 0 ]; then
        echo "--- device vera1 (tail):"; compose exec -T device-media sh -c 'tail -n 60 /scratch/vera1/device.log; tail -n 60 /scratch/vera1/tacky.log' 2>/dev/null
        for p in rita sam; do echo "--- mxrtc $p (tail):"; compose exec -T mxrtc sh -c "tail -n 30 /tmp/mxrtc-$p/daemon.log" 2>/dev/null; done
    fi
fi
