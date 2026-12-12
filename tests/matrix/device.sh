# tests/matrix.sh's device block (MATRIX_ONLY=device), sourced after
# scenarios.sh, calls.sh and media.sh (their functions and variables: check,
# has, run, bg, re, want, compose, ctl, GW, tmp). dora's REAL device -- the
# libtacky backend of TACKY_SRC (tests/matrix/device.tcl in the `device`
# container) -- signs in to another.test and speaks
# https://ns.another.im/megolm/0 (libtacky docs/protocol/megolm-0.md): its
# keys in its account's PEP, read by the gateway fork, which translates and
# holds no device state; on the Matrix side matrix-nio with its end-to-end
# encryption (tests/matrix/mxdev.py) is nina (two, then three devices),
# otto and paul on synapse.test. The scenarios are matrix-e2ee-design.md
# §7.3's (1-10), the rig brief's 12-14 (files, a call, a room), 16 (a room
# of version 12) and 17 (a device made before a room was shared), 18 (a Megolm room we
# host, a late joiner) and 19 (five fresh users' first DM messages); 11/15
# (the deb) is tests/matrix-deb.sh's, which runs scenario 1 of this block
# on the deb (DEVICE_ONLY=1). DEVICE_ONLY="1 2" runs only those scenarios' checks
# (each scenario sets up what the later ones need, so the steps of the
# earlier ones still run when a later one is asked for).
#
# The device's two installations are the profiles dora1 and dora2 (dora2 signs
# in from dora1's device link, so the two are OMEMO-linked and dora2 reads the
# sealed cross-signing seeds). Every device step prints what it saw; a check
# that fails leaves the device's own log in the scratch volume
# (/scratch/<profile>/device.log; VERBOSE=1 prints the steps' output).

if want device; then
    set +e
    ANNM=@dora:another.test
    NINA=nina%synapse.test@$GW
    NINAM=@nina:synapse.test
    OTTO=otto%synapse.test@$GW
    OTTOM=@otto:synapse.test
    PAUL=paul%synapse.test@$GW
    # stderr folded in: a driver that dies says why in its own output
    dev() { compose exec -T device tclsh9.0 /rig/device.tcl "$@" 2>&1 | grep -v "^Error: executing"; }
    mxd() { compose exec -T client python3 /rig/mxdev.py "$@" 2>&1 | grep -v "^Error: executing"; }
    # scenario N is checked (DEVICE_ONLY, or every one)
    sc() { [ -z "${DEVICE_ONLY:-}" ] || [[ " $DEVICE_ONLY " == *" $1 "* ]]; }
    # ck N DESCRIPTION COMMAND...: a check of scenario N
    ck() { local n=$1; shift; sc "$n" && check "device $n $1" "${@:2}"; }
    # val FILE SED: the first line of FILE the sed expression prints
    val() { sed -n "$2" "$1" | head -1; }
    # same A B: both non-empty and equal
    same() { [ -n "$1" ] && [ "$1" = "$2" ]; }
    and() { local a=$1 b=$2; has "$3" "$a" && has "$3" "$b"; }
    # lacks FILE REGEX MUST: FILE has a line matching MUST (the driver saw
    # what it was asked to) and none matching REGEX; an empty output (a
    # driver that died) is a failure, not a pass
    lacks() { has "$1" "$3" && ! grep -Ev '^(timeout |  seen: )' "$1" | grep -Eq -- "$2"; }
    last_e2e=${DEVICE_ONLY:+$(printf '%s\n' $DEVICE_ONLY | sort -n | tail -1)}
    # DEVICE_SKIP="2 3": those scenarios' steps are not run at all (lane ME)
    upto() { [[ " ${DEVICE_SKIP:-} " == *" $1 "* ]] && return 1; [ -z "$last_e2e" ] || [ "$1" -le "$last_e2e" ]; }
    # dora, the device's account: an XMPP user of her own, whom the blocks
    # before (ann's) never touched -- e2e-keys leaves ann a master key
    # no device of hers holds the seeds of
    ctl register dora "$DOMAIN" secret-dora >/dev/null 2>&1
    # the device container's stores are fresh with the rig (down -v)
    compose exec -T device sh -c 'rm -rf /scratch/*' >/dev/null 2>&1

    # the Matrix users, registered with their device keys up first, so
    # that whoever writes first has their devices to share a key with
    run reg mxd nina sleep:0
    run reg2 mxd otto sleep:0
    run reg3 mxd paul sleep:0

    # ---- 1. dora's device publishes its keys; Synapse sees them through the
    # gateway (megolm/0 §2 and §10: the item at the account's node, read by
    # the gateway for /keys/query; the device id §1.2's, sixteen base32
    # characters computed from the resource and the Ed25519 key)
    run d1 dev dora1 up:90 keys
    dev1=$(val "$tmp/d1" 's/^up device=\([A-Z2-7]*\) .*/\1/p')
    ck 1 "dora's libtacky device finds the gateway by itself (gateway/matrix in disco)" has "$tmp/d1" '^up .* gateway=auto'
    ck 1 "it publishes its Matrix device in its PEP (megolm/0 §1.2's id, sixteen base32 characters)" \
        sh -c "[ \$(printf %s '$dev1' | wc -c) = 16 ]"
    ck 1 "it makes the account's cross-signing keys and is signed by them (the node's cross-signing item)" has "$tmp/d1" '^up .* xsigned=1'
    run k1 mxd nina "keys:$ANNM"
    ck 1 "Synapse's /keys/query (nio) shows dora's device, self-signed" hasid "$tmp/k1" '^device ' "$dev1 selfsigned=1"
    ck 1 "and cross-signed under her self-signing key" hasid "$tmp/k1" '^device ' "$dev1 selfsigned=1 xsigned=1"
    ck 1 "her master key, and her self-signing key signed by it" \
        and '^master [^ ]+ ' '^self_signing [^ ]+ signed_by_master=1' "$tmp/k1"
    devkey=$(val "$tmp/d1" 's/^own .* ed25519=\([^ ]*\) .*/\1/p')

    if upto 2; then
    # ---- 2. an encrypted DM both ways
    run n2 mxd nina "dm:$ANNM" "expect:dm:membership=join state_key=$ANNM:60" send:dm:hello-dora-e2e
    nina_dm=$(val "$tmp/n2" 's/^room //p')
    run d2 dev dora1 "expect:$NINA:body=hello-dora-e2e .*enc=matrix:90" "state:$NINA"
    ck 2 "nina's encrypted DM: dora's device reads her first message (the room key through the to-device queue)" \
        has "$tmp/d2" 'body=hello-dora-e2e .*enc=matrix'
    ck 2 "the device knows the DM is encrypted (<room-info/>, m.room.encryption)" has "$tmp/d2" '^state encrypted=1 .*direct=1'
    run d2b dev dora1 "send:$NINA:hi-nina-e2e"
    run n2b mxd nina "expect:dm:m.room.message from=$ANNM body=hi-nina-e2e .*enc=megolm:90"
    ck 2 "dora answers, nina decrypts it (Megolm, dora's room key to her device by Olm through the gateway)" \
        has "$tmp/n2b" 'body=hi-nina-e2e .*enc=megolm'
    run d2c dev dora1 "expect:$NINA:dir=out .*body=hi-nina-e2e .*enc=matrix:30"
    ck 2 "the device's row of its answer is matrix-encrypted and not failed" lacks "$tmp/d2c" 'status=failed|timeout' 'body=hi-nina-e2e .*enc=matrix'
    # dora writes first to otto: the device asks the gateway for an encrypted DM
    run d2d dev dora1 "send:$OTTO:hello-otto-e2e"
    run o2 mxd otto accept:90 history:invited "expect:invited:m.room.encryption:30" "expect:invited:body=hello-otto-e2e .*enc=megolm:90"
    otto_dm=$(val "$tmp/o2" 's/^joined //p')
    ck 2 "dora writes first to otto: the gateway makes the DM with m.room.encryption" has "$tmp/o2" '^m.room.encryption '
    ck 2 "and otto reads her first message" has "$tmp/o2" 'body=hello-otto-e2e .*enc=megolm'
    run o2b mxd otto send:invited:hi-dora-from-otto
    run d2e dev dora1 "expect:$OTTO:body=hi-dora-from-otto .*enc=matrix:90"
    ck 2 "otto's answer reads on dora's device" has "$tmp/d2e" 'body=hi-dora-from-otto'
    fi

    if upto 3; then
    # ---- 3. dora's second device, linked from the first
    run l3 dev dora1 link:dora2
    run d3 dev dora2 up:120 keys
    dev2=$(val "$tmp/d3" 's/^up device=\([A-Z2-7]*\) .*/\1/p')
    ck 3 "dora's second device signs in from the first's device link (XEP-0484 token, OMEMO link)" has "$tmp/l3" '^link '
    ck 3 "it registers a Matrix device of its own" sh -c "[ -n '$dev2' ] && [ '$dev2' != '$dev1' ]"
    run d3x dev dora2 xsigned:90
    ck 3 "it reads the sealed cross-signing seeds and is cross-signed with no SAS" has "$tmp/d3x" '^xsigned 1'
    run k3 mxd nina "keys:$ANNM"
    ck 3 "Synapse shows dora's second device cross-signed under the same self-signing key" \
        hasid "$tmp/k3" '^device ' "$dev2 selfsigned=1 xsigned=1"
    run n3 mxd nina send:dm:to-both-devices
    run d3b dev dora2 "expect:$NINA:body=to-both-devices .*enc=matrix:90"
    run d3c dev dora1 "expect:$NINA:body=to-both-devices .*enc=matrix:90"
    ck 3 "nina's next message reads on dora's second device (nina shares with both)" has "$tmp/d3b" 'body=to-both-devices'
    ck 3 "and on the first" has "$tmp/d3c" 'body=to-both-devices'
    run d3d dev dora1 "send:$NINA:from-dora1-for-dora2"
    run d3e dev dora2 "expect:$NINA:body=from-dora1-for-dora2 .*enc=matrix:90"
    ck 3 "dora's own send from the first device reads on the second through the carbon" has "$tmp/d3e" 'body=from-dora1-for-dora2'
    fi

    if upto 4; then
    # ---- 4. rotation at the 101st message
    run d4 dev dora1 "sendn:$NINA:rot:101"
    run n4 mxd nina "count:dm:from=$ANNM body=rot [0-9]+ .*enc=megolm:101:300" "sessions:dm:$ANNM"
    ck 4 "101 messages from dora, every one decrypted by nina" has "$tmp/n4" '^count 101$'
    ck 4 "dora's outbound Megolm session rotates: no session carries more than 100" \
        sh -c "n=\$(sed -n 's/^most //p' '$tmp/n4'); [ -n \"\$n\" ] && [ \"\$n\" -le 100 ] && [ \"\$n\" -ge 50 ]"
    ck 4 "and the 101 span two sessions" sh -c "[ \$(grep -c '^session .*rot_' '$tmp/n4') -ge 2 ]"
    fi

    if upto 5; then
    # ---- 5. offline, withheld, a key request between own devices
    run d5 dev dora2 down
    run n5 mxd nina sendn:dm:while-away:3
    run d5b dev dora2 up:120 "count:$NINA:body=while-away [0-9] .*enc=matrix:3:120"
    ck 5 "dora's second device, offline while nina wrote three, reads them all on return" has "$tmp/d5b" '^count 3$'
    ck 5 "and none of them is left a placeholder" lacks "$tmp/d5b" 'unread=matrix_key' '^count 3$'
    # nina blocks dora's second device: the key withheld from it alone
    run d5c dev dora1 down
    run n5c mxd nina "blacklist:$ANNM:$dev2" send:dm:not-for-dora2
    run d5d dev dora2 "expect:$NINA:unread=matrix_key:90"
    ck 5 "a message whose key dora's second device lacks is a placeholder there (Message.unreadable matrix_key)" \
        has "$tmp/d5d" 'unread=matrix_key'
    run n5d mxd nina "send:dm:not-for-dora2-either" "withheld:dm:$ANNM:$dev2"
    run d5e dev dora2 "expect:$NINA:body=The key to this message was withheld: the sender's device has blocked this device.*unread=matrix_key:90"
    ck 5 "nina's m.room_key.withheld (m.blacklisted) shows its reason in the placeholder" has "$tmp/d5e" 'was withheld'
    run n5e mxd nina "unblacklist:$ANNM:$dev2"
    # the first device back: the second asks it for the key, and decrypts in place
    run d5f dev dora1 up:120 "expect:$NINA:body=not-for-dora2 .*enc=matrix:90"
    ck 5 "dora's first device read what was withheld from the second" has "$tmp/d5f" 'body=not-for-dora2 '
    run d5g dev dora2 "request_keys:$NINA" "expect:$NINA:body=not-for-dora2 .*enc=matrix:120"
    ck 5 "the second device's m.room_key_request is answered by the first (m.forwarded_room_key): decrypted in place" \
        has "$tmp/d5g" 'body=not-for-dora2 .*enc=matrix'
    fi

    if upto 6; then
    # ---- 6. nina adds a device: dora's devices are told and share with it
    run n6 mxd nina@2 sleep:0
    run d6 dev dora1 sleep:8 "devices:$NINAM"
    ck 6 "nina's new device reaches dora's device (m.device_list_update as the gateway's PEP notification)" \
        sh -c "[ \$(grep -c '^device $NINAM ' '$tmp/d6') -ge 2 ]"
    run d6b dev dora1 "send:$NINA:for-ninas-new-device"
    run n6b mxd nina@2 "expect:${nina_dm:-dm}:body=for-ninas-new-device .*enc=megolm:90"
    ck 6 "and dora's next message reads on nina's new device (the room key shared with it)" has "$tmp/n6b" 'body=for-ninas-new-device'
    fi

    if upto 7; then
    # ---- 7. emoji verification, dora <-> nina (to-device m.sas.v1)
    run n7a mxd nina xsign
    ninadev=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mxdev-nina/session.json"))["device"])' 2>/dev/null)
    sleep 5
    bg n7 mxd nina sas-respond:120
    run d7 dev dora1 "verify:$NINAM:$ninadev" "sas:keys:90" sas_match "sas:done:90" "devices:$NINAM"
    wait
    nemoji=$(val "$tmp/n7" 's/^sas emoji=\([^ ]*\) decimal=\([^ ]*\)$/\1 \2/p')
    demoji=$(val "$tmp/d7" 's/^sas .*stage=keys emoji=\([^ ]*\) decimal=\([^ ]*\) .*/\1 \2/p')
    ck 7 "nina's MAC method is one the device offered (hkdf-hmac-sha256.v2)" has "$tmp/n7" '^sas start macs=hkdf-hmac-sha256.v2'
    ck 7 "the seven emoji and three decimals are the same on both ends" same "$nemoji" "$demoji"
    ck 7 "the device's verification ends done" has "$tmp/d7" '^sas .*stage=done'
    ck 7 "nina's side checks dora's device key and master key MACs" has "$tmp/n7" "^sas done verified=.*ed25519:$dev1.* master=1"
    ck 7 "dora's device shows nina's device verified" has "$tmp/d7" "^device $NINAM $ninadev trust=verified"
    # the verification reaches dora's other device: the master keys she
    # verified are synced sealed (https://ns.another.im/matrix-verified/0)
    run d7s dev dora2 sleep:10 "devices:$NINAM"
    ck 7 "dora's second device shows nina's cross-signed device verified too (the synced verified list)" \
        has "$tmp/d7s" "^device $NINAM $ninadev trust=verified"
    # a mismatch: nina asks, says the emoji differ
    bg n7m mxd nina "sas-request:$ANNM:$dev1:120:mismatch"
    run d7m dev dora1 "sas:requested:60" sas_accept "sas:cancelled:90"
    wait
    ck 7 "nina's request to dora's device is accepted (ready), the keys exchanged" has "$tmp/n7m" '^sas emoji='
    ck 7 "a mismatch cancels with m.mismatched_sas on the device" has "$tmp/d7m" '^sas .*stage=cancelled .*reason=m.mismatched_sas'
    fi

    if upto 8; then
    # ---- 8. redaction both ways, history kept
    run n8 mxd nina send:dm:to-be-redacted
    nev=$(val "$tmp/n8" 's/^sent //p')
    run d8 dev dora1 "expect:$NINA:body=to-be-redacted .*enc=matrix:90" "nrows:$NINA"
    rows8=$(val "$tmp/d8" 's/^nrows //p')
    run n8b mxd nina "redact:dm:$nev"
    run d8b dev dora1 "expect:$NINA:origin=$(re "$nev") retracted=1:90" "revisions:$NINA:seen" "nrows:$NINA"
    ck 8 "nina's redaction retracts dora's row (m.room.redaction)" has "$tmp/d8b" "retracted=1"
    ck 8 "what it said is kept as its revision" has "$tmp/d8b" '^revision to-be-redacted$'
    ck 8 "no row is deleted" same "$rows8" "$(val "$tmp/d8b" 's/^nrows //p')"
    run d8c dev dora1 "send:$NINA:dora-will-retract"
    run n8c mxd nina "expect:dm:body=dora-will-retract .*enc=megolm:90"
    aev=$(val "$tmp/n8c" 's/.* id=\([^ ]*\)$/\1/p')
    run d8d dev dora1 "retract:$NINA:sent"
    run n8d mxd nina "expect:dm:m.room.redaction from=$ANNM redacts=$(re "$aev"):90"
    ck 8 "dora's retraction is an m.room.redaction of her event on Synapse (<redact/>)" has "$tmp/n8d" "redacts=$(re "$aev")"
    fi

    if upto 9; then
    # ---- 9. a plain DM stays plain (blocks 2-7 are the rest of WP1's suite)
    run p9 mxd paul "plaindm:$ANNM" "expect:plaindm:membership=join state_key=$ANNM:60" send:plaindm:plain-hello
    run d9 dev dora1 "expect:$PAUL:body=plain-hello:90" "state:$PAUL" "send:$PAUL:plain-back"
    ck 9 "paul's unencrypted DM reads on the device as plain text" and 'body=plain-hello' '^state encrypted=0' "$tmp/d9"
    ck 9 "and the row is not a matrix-encrypted one" lacks "$tmp/d9" 'body=plain-hello .*enc=matrix' 'body=plain-hello'
    run p9b mxd paul "expect:plaindm:m.room.message from=$ANNM body=plain-back:90"
    ck 9 "dora's answer in it is a plain m.text" and 'body=plain-back' . "$tmp/p9b"
    ck 9 "not Megolm" lacks "$tmp/p9b" 'body=plain-back .*enc=megolm' 'body=plain-back'
    fi

    if upto 10; then
    # ---- 10. the gateway restarted mid-conversation
    run d10a dev dora2 down
    run n10a mxd nina sendn:dm:queued-over-restart:2
    sleep 5
    compose restart -t 30 ejabberd >/dev/null 2>&1
    for _ in $(seq 60); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    sleep 5
    run d10 dev dora1 online:120 "devices:$NINAM"
    ck 10 "dora's first device is back online after the restart" has "$tmp/d10" '^online'
    run n10 mxd nina send:dm:after-restart
    run d10b dev dora1 "expect:$NINA:body=after-restart .*enc=matrix:120" "send:$NINA:dora-after-restart"
    ck 10 "nina's next message decrypts on dora's device (keys and sessions survived)" has "$tmp/d10b" 'body=after-restart .*enc=matrix'
    run n10b mxd nina "expect:dm:body=dora-after-restart .*enc=megolm:90"
    ck 10 "and dora's answer on nina's" has "$tmp/n10b" 'body=dora-after-restart'
    run d10c dev dora2 up:120 "count:$NINA:body=queued-over-restart [0-9] .*enc=matrix:2:120"
    ck 10 "the to-device queue kept across the restart: the second device reads what was queued" has "$tmp/d10c" '^count 2$'
    run k10 mxd nina "keys:$ANNM"
    ck 10 "Synapse still sees both of dora's devices cross-signed" \
        sh -c "[ \$(grep -c '^device .* selfsigned=1 xsigned=1' '$tmp/k10') -ge 2 ]"
    fi

    if upto 12; then
    # ---- 12. encrypted files both ways
    run d12 dev dora1 "file:$NINA:report.pdf:5000:application/pdf"
    fsha=$(val "$tmp/d12" 's/^file sha256=\([0-9a-f]*\) .*/\1/p')
    run n12 mxd nina "expect:dm:from=$ANNM body=report.pdf msgtype=m.file media=mxc://another.test/[^ ]+ enc=megolm:120" download:seen
    ck 12 "dora's file is nina's m.file with an EncryptedFile on an mxc of another.test (<media-id/>)" \
        has "$tmp/n12" 'msgtype=m.file media=mxc://another.test/'
    ck 12 "Synapse fetches it over federation and nina decrypts dora's bytes" \
        same "$fsha" "$(val "$tmp/n12" 's/^downloaded \([0-9a-f]*\) .*/\1/p')"
    run n12b mxd nina image:dm:cat.png
    isha=$(val "$tmp/n12b" 's/^uploaded [^ ]* \([0-9a-f]*\) .*/\1/p')
    run d12b dev dora1 "expect:$NINA:att=cat.png,[0-9]+,image/png,mxc:[^ ]+:120" "download:$NINA:seen"
    ck 12 "nina's encrypted image is a share on dora's row (the mxc, with its key)" has "$tmp/d12b" 'att=cat.png,'
    ck 12 "the device fetches the gateway's copy (<media-fetch/>), checks and decrypts it: nina's bytes" \
        same "$isha" "$(val "$tmp/d12b" 's/^downloaded sha256=\([0-9a-f]*\) .*/\1/p')"
    fi

    if upto 13; then
    # ---- 13. a 1:1 call in the encrypted DM (the device on the mock media backend)
    sdp='v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:nina\r\na=ice-pwd:ninapwdninapwdninapwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:active\r\na=mid:0\r\na=sendrecv\r\n'
    run d13 dev dora1 "call:$NINA"
    run n13 mxd nina "expect:dm:m.call.invite from=$ANNM call_id=[^ ]+ .*enc=megolm:90"
    cid=$(val "$tmp/n13" 's/.* call_id=\([^ ]*\) .*/\1/p')
    ck 13 "dora's call reaches nina as an m.call.invite inside Megolm" has "$tmp/n13" '^m.call.invite .*enc=megolm'
    run n13b mxd nina "expect:dm:m.call.candidates from=$ANNM call_id=$cid:30" \
        "event:dm:m.call.answer:{\"call_id\":\"$cid\",\"party_id\":\"ninaparty\",\"version\":\"1\",\"answer\":{\"type\":\"answer\",\"sdp\":\"$sdp\"}}" \
        "expect:dm:m.call.select_answer from=$ANNM call_id=$cid selected=ninaparty .*enc=megolm:90"
    ck 13 "dora's candidates follow it" has "$tmp/n13b" '^m.call.candidates '
    ck 13 "nina's answer is taken: dora's select_answer names her party" has "$tmp/n13b" 'selected=ninaparty'
    run d13b dev dora1 connected "callev:Active:60" hangup "callev:Ended:60"
    ck 13 "the call is active on the device" has "$tmp/d13b" '^callev Active'
    run n13c mxd nina "expect:dm:m.call.hangup from=$ANNM call_id=$cid reason=user_hangup:60"
    ck 13 "dora's hangup reaches nina (user_hangup)" has "$tmp/n13c" 'reason=user_hangup'
    # nina calls dora
    run n13d mxd nina "event:dm:m.call.invite:{\"call_id\":\"ninacall1\",\"party_id\":\"ninaparty\",\"version\":\"1\",\"lifetime\":60000,\"invitee\":\"$ANNM\",\"offer\":{\"type\":\"offer\",\"sdp\":\"$(printf '%s' "$sdp" | sed 's/a=setup:active/a=setup:actpass/')\"}}"
    run d13d dev dora1 "callev:Incoming:90" answer
    ck 13 "nina's invite rings dora's device" has "$tmp/d13d" '^callev Incoming sid=ninacall1'
    run n13e mxd nina "expect:dm:m.call.answer from=$ANNM call_id=ninacall1 .*enc=megolm:60" \
        "event:dm:m.call.hangup:{\"call_id\":\"ninacall1\",\"party_id\":\"ninaparty\",\"version\":\"1\",\"reason\":\"user_hangup\"}"
    ck 13 "dora's answer reaches nina" has "$tmp/n13e" '^m.call.answer '
    run d13e dev dora1 "callev:Ended:60"
    ck 13 "nina's hangup ends the call on the device" has "$tmp/d13e" '^callev Ended sid=ninacall1'
    fi

    if upto 14; then
    # ---- 14. an encrypted room with nina and otto
    run n14 mxd nina room:e2eroom "invite:e2eroom:$ANNM" "invite:e2eroom:$OTTOM"
    room14=$(val "$tmp/n14" 's/^room //p')
    run o14 mxd otto accept:60 history:invited
    run d14 dev dora1 invites:90 encrypted:room:60 "state:room" "members:room"
    ck 14 "nina's invite to her encrypted room reaches dora's device (a MUC invite) and it joins" has "$tmp/d14" '^invited '
    ck 14 "the device sees the room encrypted, with its members" has "$tmp/d14" '^state encrypted=1 .*direct=0'
    run d14b dev dora1 "send:room:hello-room-e2e"
    run n14b mxd nina "expect:e2eroom:body=hello-room-e2e .*enc=megolm:90"
    run o14b mxd otto "expect:${room14:-invited}:body=hello-room-e2e .*enc=megolm:90"
    ck 14 "dora's message in the room: nina reads it" has "$tmp/n14b" 'body=hello-room-e2e'
    ck 14 "and otto (the room key to every member's devices)" has "$tmp/o14b" 'body=hello-room-e2e'
    run n14c mxd nina send:e2eroom:nina-in-room
    run d14c dev dora1 "expect:room:body=nina-in-room .*enc=matrix:90" "devices:$NINAM"
    ck 14 "nina's message in the room reads on dora's device" has "$tmp/d14c" 'body=nina-in-room'
    # nina's third device joins her account. dora verified nina (7), so the
    # new device, which nobody verified, gets m.room_key.withheld m.unverified
    # in place of the key (libtacky d17ad3163: Megolm trust as OMEMO's, the
    # owner's ruling of 2026-11-30)
    run n14x mxd nina@3 sleep:0
    run d14x dev dora1 sleep:8 "send:room:for-nina3" "devices:$NINAM"
    run n14y mxd nina@3 "expect:${room14:-e2eroom}:body=for-nina3 .*enc=megolm:20"
    # the one dora's device did not list before
    nina3=$(sed -n "s/^device $(re "$NINAM") \([^ ]*\) trust=unverified .*/\1/p" "$tmp/d14x" |
        grep -vxF -f <(sed -n "s/^device $(re "$NINAM") \([^ ]*\) .*/\1/p" "$tmp/d14c"; echo -) | head -1)
    ck 14 "nina's device added mid-room, not verified, is listed so on dora's device" test -n "$nina3"
    ck 14 "and gets no key of dora's next message (withheld m.unverified)" \
        sh -c "grep -q '^timeout body=for-nina3' '$tmp/n14y' && ! grep -Ev '^(timeout |  seen: )' '$tmp/n14y' | grep -q 'body=for-nina3'"
    # dora verifies that device: her next message reads on it (the session's
    # key shared to it now, or a new session's)
    run d14t dev dora1 "trust:$NINAM:${nina3:-none}:verified" sleep:4 "send:room:after-trust-nina3"
    run n14t mxd nina@3 "expect:${room14:-e2eroom}:body=after-trust-nina3 .*enc=megolm:60"
    ck 14 "once dora verifies it, that device reads her next message" has "$tmp/n14t" 'body=after-trust-nina3 .*enc=megolm'
    # otto leaves: dora's next message is under a new session
    run o14c mxd otto "leave:${room14:-invited}"
    run d14d dev dora1 sleep:8 "send:room:after-otto-left"
    run n14d mxd nina "expect:e2eroom:body=after-otto-left .*enc=megolm:90" "sessions:e2eroom:$ANNM"
    # (AUDIT-B B26) compared with after-trust-nina3's session, the one in use just
    # before the leave: hello-room-e2e's had already rotated for nina's third
    # device, so a comparison with it passed with no leave rotation at all.
    ck 14 "after otto leaves, dora's next message is under a new Megolm session" \
        sh -c "s1=\$(sed -n 's/^session \([^ ]*\) [0-9]* .*after-trust-nina3$/\1/p' '$tmp/n14d'); s2=\$(sed -n 's/^session \([^ ]*\) [0-9]* .*after-otto-left$/\1/p' '$tmp/n14d'); [ -n \"\$s1\" ] && [ -n \"\$s2\" ] && [ \"\$s1\" != \"\$s2\" ]"
    # his driver ran and waited the whole 20 s (its own `timeout` line, which
    # has/lacks skip, is the proof) and saw no such message
    run o14d mxd otto "expect:${room14:-invited}:body=after-otto-left .*enc=megolm:20"
    ck 14 "and otto, gone, does not read it" \
        sh -c "grep -q '^timeout body=after-otto-left' '$tmp/o14d' && ! grep -Ev '^(timeout |  seen: )' '$tmp/o14d' | grep -q 'body=after-otto-left'"
    fi

    if upto 16; then
    # ---- 16. an encrypted room (Synapse's version 12) with more events
    # before dora's join than the gateway's get_missing_events window (10)
    # holds: create, nina's join, power levels, alias, join rules, history
    # visibility, encryption, name (8), otto invited (9) and joined (10),
    # dora invited (11), her join 12th. The earliest missing event is
    # nina's own join, whose prev event (the create event) the gateway has
    # from send_join only: its /state is the state BEFORE it, which the
    # gateway once kept as the state after it, and then refused nina's
    # join and power levels ("not allowed by the state before it").
    # ejabberd's own log names no event of room $1 refused
    not_refused() {
        [ -n "$1" ] && compose exec -T ejabberd sh -c 'cat /opt/ejabberd/logs/ejabberd.log*' >"$tmp/log16" 2>/dev/null &&
            ! grep -F -- "$1" "$tmp/log16" | grep -q 'not allowed by the state before it'
    }
    run n16 mxd nina room:v12room "invite:v12room:$OTTOM"
    room16=$(val "$tmp/n16" 's/^room //p')
    run o16 mxd otto "join:#v12room:synapse.test"
    run n16b mxd nina "invite:v12room:$ANNM"
    # the device asks <room-info/> itself: the gateway's answer is what
    # this scenario checks, asked once the join is through (encrypted:
    # waits for it; asked right after the accept, the gateway had no room
    # process yet and answered item-not-found)
    run d16 dev dora1 invites:90 encrypted:room:60 roominfo:room "state:room" "members:room"
    # a version 12 room id is the create event's hash, no server in it
    ck 16 "the room is of version 12 (its id names no server)" sh -c "case '$room16' in '!'*:*|'') exit 1;; esac"
    ck 16 "dora's device joins nina's encrypted room of 11 events before her" has "$tmp/d16" '^invited '
    ck 16 "its <room-info/>: encrypted, the device sees it so, with its three members" \
        and '^roominfo ok ' '^state encrypted=1 .*direct=0 .*members=3 ' "$tmp/d16"
    ck 16 "the gateway took nina's join and power levels (no event refused by the state before it)" \
        not_refused "$room16"
    run d16b dev dora1 "send:room:hello-v12-room"
    run n16c mxd nina "expect:v12room:body=hello-v12-room .*enc=megolm:90"
    ck 16 "dora's message in it: nina decrypts it (Megolm)" has "$tmp/n16c" 'body=hello-v12-room .*enc=megolm'
    run n16d mxd nina send:v12room:nina-in-v12-room
    run d16c dev dora1 "expect:room:body=nina-in-v12-room .*enc=matrix:90"
    ck 16 "nina's message in it reads on dora's device" has "$tmp/d16c" 'body=nina-in-v12-room'
    fi

    if upto 17; then
    # ---- 17. a device made while no room was shared (the LAN sandbox's
    # mx2): Synapse sends m.device_list_update only to the servers already
    # sharing a room with the user, so quin's keys as the gateway serves
    # them (megolm/0 §10: the pubsub items at quin%synapse.test@GW, a key
    # query of synapse.test within its budget), read before any room was
    # shared, miss the device he signs in with after; once he shares a room
    # with dora they are asked again and her device told, and the room key
    # reaches that new device too
    QUINM=@quin:synapse.test
    xk17() { compose exec -T client python3 /rig/xmppkeys.py dora@another.test secret-dora/k17 "$@" 2>&1; }
    run q17 mxd quin sleep:0
    run x17 xk17 "query:$QUINM"
    run q17b mxd quin@2 sleep:0
    run x17b xk17 "query:$QUINM"
    quin2=$(compose exec -T client python3 -c 'import json; print(json.load(open("/tmp/mxdev-quin-2/session.json"))["device"])' 2>/dev/null)
    ck 17 "the gateway took quin's keys while no room was shared with him (one device)" \
        has "$tmp/x17" "^user $QUINM devices=[A-Z]+\$"
    ck 17 "his second device, made after, is not in the copy the gateway serves within the hour" \
        sh -c "[ -n '$quin2' ] && grep -q '^user $QUINM devices=' '$tmp/x17b' && ! grep -q '$quin2' '$tmp/x17b'"
    run q17c mxd quin room:dcroom "invite:dcroom:$ANNM"
    room17=$(val "$tmp/q17c" 's/^room //p')
    run d17 dev dora1 invites:90 encrypted:room:60 roominfo:room "state:room"
    ck 17 "dora's device joins quin's encrypted room" and '^invited ' '^state encrypted=1 ' "$tmp/d17"
    run x17c xk17 "query:$QUINM"
    ck 17 "the room shared, the gateway asks synapse.test again: both his devices" \
        sh -c "[ -n '$quin2' ] && grep -q '^user $QUINM devices=.*$quin2' '$tmp/x17c'"
    run d17b dev dora1 "send:room:hello-quin-both"
    run q17d mxd quin@2 "expect:${room17:-dcroom}:body=hello-quin-both .*enc=megolm:90"
    run q17e mxd quin "expect:dcroom:body=hello-quin-both .*enc=megolm:90"
    ck 17 "dora's message: quin's device made before the room was shared decrypts it" \
        has "$tmp/q17d" 'body=hello-quin-both .*enc=megolm'
    ck 17 "and his first" has "$tmp/q17e" 'body=hello-quin-both .*enc=megolm'
    fi

    if upto 18; then
    # ---- 18. a Megolm room HOSTED BY US, made from the app and joined by
    # Matrix users (lane ME, round nb, 2026-11-27): dora's device joins
    # #dsafe%another.test@$GW, which makes the room on the gateway (its id
    # !..:another.test, dora its owner at 100), turns m.room.encryption on
    # with <encryption/> (set_encrypted), invites nina and otto (XEP-0045
    # mediated invites, the gateway's m.room.member invites over federation);
    # they join over federation from synapse.test, and every message both
    # ways is Megolm; otto's leave rotates dora's session; paul, invited
    # after, joins and reads what is said after his join (shared history
    # carries no keys: what was said before stays unreadable, as in Element)
    DS="#dsafe%another.test@$GW"
    run d18 dev dora1 "join:$DS:dora" "setenc:room" "encrypted:room:30" "state:room" \
        "invite:room:$NINA" "invite:room:$OTTO"
    ck 18 "dora's device makes #dsafe on the gateway (another.test hosts it)" has "$tmp/d18" '^join ok'
    ck 18 "set_encrypted turns Megolm on in the room she made (<encryption/>)" has "$tmp/d18" '^encrypted 1'
    ck 18 "the device sees its room encrypted, room id of another.test" has "$tmp/d18" '^state encrypted=1 room=![^ ]*:another.test .*direct=0'
    run n18 mxd nina accept:90 history:invited
    run o18 mxd otto accept:90 history:invited
    ck 18 "nina, invited from the app, joins the room over federation" has "$tmp/n18" '^joined !.*:another.test'
    ck 18 "otto too" has "$tmp/o18" '^joined !.*:another.test'
    run d18b dev dora1 sleep:8 "members:room" "send:room:hello-our-room"
    ck 18 "the device sees nina and otto as members" sh -c "grep -q '^member @nina:synapse.test' '$tmp/d18b' && grep -q '^member @otto:synapse.test' '$tmp/d18b'"
    run n18b mxd nina "expect:invited:body=hello-our-room .*enc=megolm:90"
    run o18b mxd otto "expect:invited:body=hello-our-room .*enc=megolm:90"
    ck 18 "dora's message in the room we host: nina decrypts it (Megolm)" has "$tmp/n18b" 'body=hello-our-room .*enc=megolm'
    ck 18 "and otto" has "$tmp/o18b" 'body=hello-our-room .*enc=megolm'
    run n18c mxd nina "send:invited:nina-in-our-room"
    run d18c dev dora1 "expect:room:body=nina-in-our-room .*enc=matrix:90"
    ck 18 "nina's message reads on dora's device" has "$tmp/d18c" 'body=nina-in-our-room .*enc=matrix'
    run o18c mxd otto "send:invited:otto-in-our-room"
    run n18d mxd nina "expect:invited:body=otto-in-our-room .*enc=megolm:90"
    ck 18 "otto's message reaches nina between two Synapse users in our room (Megolm)" has "$tmp/n18d" 'body=otto-in-our-room .*enc=megolm'
    run d18d dev dora1 "expect:room:body=otto-in-our-room .*enc=matrix:90"
    ck 18 "and dora's device" has "$tmp/d18d" 'body=otto-in-our-room .*enc=matrix'
    # otto leaves: the next message is under a new session he cannot read
    run o18d mxd otto "leave:invited"
    run d18e dev dora1 sleep:8 "send:room:after-otto-left-ours"
    run n18e mxd nina "expect:invited:body=after-otto-left-ours .*enc=megolm:90" "sessions:invited:$ANNM"
    ck 18 "after otto's leave dora's next message is under a new Megolm session" \
        sh -c "s1=\$(sed -n 's/^session \([^ ]*\) [0-9]* .*hello-our-room$/\1/p' '$tmp/n18e'); s2=\$(sed -n 's/^session \([^ ]*\) [0-9]* .*after-otto-left-ours$/\1/p' '$tmp/n18e'); [ -n \"\$s1\" ] && [ -n \"\$s2\" ] && [ \"\$s1\" != \"\$s2\" ]"
    run o18e mxd otto "expect:invited:body=after-otto-left-ours .*enc=megolm:20"
    ck 18 "and otto, gone, does not read it" \
        sh -c "grep -q '^timeout body=after-otto-left-ours' '$tmp/o18e' && ! grep -Ev '^(timeout |  seen: )' '$tmp/o18e' | grep -q 'body=after-otto-left-ours'"
    # paul joins late: what is said after his join reads, what was before does not
    run d18f dev dora1 "invite:room:$PAUL"
    run p18 mxd paul accept:90 history:invited
    ck 18 "paul, invited late, joins" has "$tmp/p18" '^joined !.*:another.test'
    run d18g dev dora1 sleep:8 "send:room:for-paul-after-join"
    run p18b mxd paul "expect:invited:body=for-paul-after-join .*enc=megolm:90" "expect:invited:body=hello-our-room .*enc=megolm:10"
    ck 18 "paul reads what dora says after his join" has "$tmp/p18b" 'body=for-paul-after-join .*enc=megolm'
    # (`has` skips the timeout lines: grep for it)
    ck 18 "and not what she said before it (no history keys shared)" \
        sh -c "grep -q '^timeout body=hello-our-room' '$tmp/p18b' && ! grep -Ev '^(timeout |  seen: )' '$tmp/p18b' | grep -q 'body=hello-our-room'"
    fi

    if upto 19; then
    # ---- 19. the first message of a DM the Matrix side opens, five times
    # (lane MG-DV): five fresh Synapse users each make an encrypted DM with
    # dora and write first; her device must read every first message. The
    # room key comes in the same /send as the new room's state, and the
    # gateway dropped it ("shares no room with it") when it took the key
    # before the PDUs that make the room shared
    for i in 1 2 3 4 5; do
        u=fresh$i
        run r19$i mxd $u sleep:0
        run m19$i mxd $u "dm:$ANNM" "expect:dm:membership=join state_key=$ANNM:60" "send:dm:first-from-$u"
        run d19$i dev dora1 "expect:$u%synapse.test@$GW:body=first-from-$u .*enc=matrix:45"
        ck 19 "fresh user $i's DM: dora's device reads the first message" has "$tmp/d19$i" "body=first-from-$u .*enc=matrix"
    done
    fi

    if [ "$fail" != 0 ]; then
        for p in dora1 dora2; do
            echo "--- device $p (tail):"
            compose exec -T device sh -c "tail -n 40 /scratch/$p/device.log" 2>/dev/null
        done
    fi
fi
