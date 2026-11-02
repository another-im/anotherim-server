# tests/matrix.sh's todevice block, sourced after scenarios.sh, calls.sh and
# media.sh (their functions and variables: check, has, run, bg, want,
# compose, xmpp, ANN, tmp). The gateway's per-device queue
# (mod_matrix_gw_todevice, README "The devices' queues"): ann's XMPP
# resource registers as a Matrix device (urn:tacky:matrix-e2e:0 <device/>,
# mod_matrix_gw_e2e's) and takes the queue's items after <resume/> as a
# device does (xmpp.py answers each `result`); bob on synapse.test
# (mxtodevice.py) sends it a to-device message through Synapse's
# sendToDevice (m.direct_to_device over the federation) and gets one back
# from ann's <to-device/>; an item for the device while it is offline
# waits and comes when it is back. MATRIX_ONLY=todevice runs it alone.

if want todevice; then
    set +e
    mxt() { compose exec -T client python3 /rig/mxtodevice.py "$@"; }
    ANNDEV=RIGDEVANNA
    ANNTD="ann@another.test secret-ann/tdrig"
    run tdb0 mxt bob whoami
    bobdev=$(sed -n 's/^device //p' "$tmp/tdb0")

    # bob -> ann's device: ann registers and resumes, then bob sends; ann's
    # device answers the item and sends a message back to bob's device
    bg td1 xmpp $ANNTD "device:$ANNDEV" resume \
        "expect:^item to-device .*sender=@bob:synapse.test .*device=$ANNDEV json=.*from-bob-1:60" \
        "todevice:m.dummy:td-$$-1:${bobdev:-NONE}:@bob:synapse.test {\"x\":\"from-ann-1\"}" sleep:1
    sleep 6
    run tdb1 mxt bob "todevice:m.dummy:$ANNDEV:@ann:another.test {\"x\":\"from-bob-1\"}"
    wait
    check "todevice ann's resource registers as the Matrix device $ANNDEV" has "$tmp/td1" "^device result user=@ann:another.test"
    check "todevice <resume/> names the device" has "$tmp/td1" "^resume device=$ANNDEV queued=[0-9]+ count=[0-9]+"
    check "todevice bob's sendToDevice reaches ann's device as a queue item (m.direct_to_device in)" \
        has "$tmp/td1" "^item to-device seq=[0-9]+ type=m.dummy sender=@bob:synapse.test .*json=.*from-bob-1"
    check "todevice ann's <to-device/> is accepted" has "$tmp/td1" "^to-device result"
    run tdb2 mxt bob "expect-todevice:^todevice m.dummy from=@ann:another.test content=.*from-ann-1:60"
    check "todevice ann's <to-device/> reaches bob's device (m.direct_to_device out)" \
        has "$tmp/tdb2" "^todevice m.dummy from=@ann:another.test"

    # ann's device offline: bob's next message waits in the gateway's queue
    # and comes when the device is back (its presence or <resume/>)
    run tdb3 mxt bob "todevice:m.dummy:$ANNDEV:@ann:another.test {\"x\":\"from-bob-2\"}"
    sleep 5
    run td3 xmpp $ANNTD "device:$ANNDEV" resume "expect:^item to-device .*json=.*from-bob-2:60" sleep:2 resume
    check "todevice an item for the device while it was offline comes when it is back" \
        has "$tmp/td3" "^item to-device .*from-bob-2"
    check "todevice the item answered, nothing is left queued" has "$tmp/td3" "^resume device=$ANNDEV queued=0 "
fi
