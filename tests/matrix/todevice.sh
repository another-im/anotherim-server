# tests/matrix.sh's todevice block, sourced after scenarios.sh, calls.sh and
# media.sh (their functions and variables: check, has, run, bg, want,
# compose, xmpp, ANN, tmp). To-device messages as megolm-0 §3 has them:
# bob on synapse.test (mxtodevice.py) sends one to a device of ann's
# through Synapse's sendToDevice (m.direct_to_device over the federation),
# which the gateway hands to ann's BARE JID as a <message/> with
# <to-device/> and <store/>, so that a resource online gets it and the
# archive keeps it; ann's <message><to-device/></message> to bob's JID at
# the gateway reaches bob's device the other way. The gateway knows no
# device of ann's and keeps no queue. MATRIX_ONLY=todevice runs it alone.

if want todevice; then
    set +e
    mxt() { compose exec -T client python3 /rig/mxtodevice.py "$@"; }
    ANNDEV=RIGDEVANNAAAAAAA
    ANNTD="ann@another.test secret-ann/tdrig"
    run tdb0 mxt bob whoami
    bobdev=$(sed -n 's/^device //p' "$tmp/tdb0")

    # ann's device writes to bob's first (no room is shared in this block:
    # the gateway takes bob's to-device messages for ann only once she wrote
    # to him, AUDIT2 S6), then bob's message reaches her bare JID
    bg td1 xmpp $ANNTD \
        "todevice:m.dummy:td-$$-1:${bobdev:-NONE}:@bob:synapse.test {\"x\":\"from-ann-1\"}" \
        "expect:from=bob%synapse.test@$GW .*todevice type=m.dummy .*devices=$ANNDEV json=.*from-bob-1:60" sleep:1
    sleep 6
    run tdb1 mxt bob "todevice:m.dummy:$ANNDEV:@ann:another.test {\"x\":\"from-bob-1\"}"
    wait
    check "todevice bob's sendToDevice reaches ann's bare JID as <to-device/> (m.direct_to_device in)" \
        has "$tmp/td1" "^message type=chat from=bob%synapse.test@$GW .*todevice type=m.dummy .*devices=$ANNDEV json=.*from-bob-1"
    check "todevice ann's <to-device/> message is sent" has "$tmp/td1" "^to-device sent "
    check "todevice no error comes back for it" sh -c "! grep -q '^message type=error' '$tmp/td1'"
    run tdb2 mxt bob "expect-todevice:^todevice m.dummy from=@ann:another.test content=.*from-ann-1:60"
    check "todevice ann's <to-device/> reaches bob's device (m.direct_to_device out)" \
        has "$tmp/tdb2" "^todevice m.dummy from=@ann:another.test"

    # ann offline: bob's next message is kept in her archive (<store/>),
    # where a device finds it at its catch-up
    run tdb3 mxt bob "todevice:m.dummy:$ANNDEV:@ann:another.test {\"x\":\"from-bob-2\"}"
    sleep 5
    run td3 xmpp $ANNTD mam "expect:^archived .*todevice type=m.dummy .*json=.*from-bob-2:60"
    check "todevice a message for ann while she was offline is in her archive" \
        has "$tmp/td3" "^archived .*todevice type=m.dummy .*from-bob-2"
fi
