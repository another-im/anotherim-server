# tests/matrix.sh's end-to-end keys block (e2e-keys), sourced after
# scenarios.sh, calls.sh and media.sh (their functions and variables:
# check, has, run, rx, want, compose, ANN, GW, tmp). ann's devices speak
# urn:tacky:matrix-e2e:0 to the gateway (xmppkeys.py: <device/>,
# <keys-upload/>, <signing-keys/>, <keys-query/>, <keys-claim/>, keys made
# with vodozemac as libtacky makes them); kay on synapse.test asks Synapse
# for them (mxkeys.py: the client API's /keys/query and /keys/claim), which
# Synapse gets from the gateway over federation (/user/devices,
# /user/keys/query, /user/keys/claim, m.device_list_update,
# m.signing_key_update), and ann asks the gateway for kay's.
# MATRIX_ONLY=e2e-keys (or keys) runs it alone.

if want e2e-keys || want keys; then
    set +e
    KAY=kay%synapse.test@$GW
    xk() { compose exec -T client python3 /rig/xmppkeys.py "$@"; }
    mk() { compose exec -T client python3 /rig/mxkeys.py "$@"; }
    ed() { sed -n "s/.*$1.* ed25519=\([^ ]*\).*/\1/p" "$2" | head -1; }

    # kay's direct chat with ann: the room that makes synapse.test a server
    # ann's device-list changes go to
    run kay0 mx kay dm:@ann:another.test send:dm:keys-hello "expect:dm:membership=join state_key=@ann:another.test:30"
    check "e2e-keys kay's direct chat with ann is up" has "$tmp/kay0" "membership=join"

    # ann's first device: registered, keys uploaded (one one-time key and a
    # fallback key), a tampered upload refused
    run ann1 xk ann@another.test secret-ann/e2e1 register:ANNDEVONE upload:1 tamper
    check "e2e-keys <device/> binds ann's device and names her Matrix user" \
        has "$tmp/ann1" '^device ANNDEVONE @ann:another.test [0-9]+$'
    check "e2e-keys <keys-upload/> takes the self-signed device keys, counts the one-time key" \
        has "$tmp/ann1" '^count 1 ed25519='
    check "e2e-keys a tampered DeviceKeys is refused not-acceptable <bad-signature/>" \
        has "$tmp/ann1" '^error (not-acceptable bad-signature|bad-signature not-acceptable)$'
    k1=$(ed "count 1" "$tmp/ann1")

    # Synapse asks for them over federation
    run kay1 mk kay query:@ann:another.test
    check "e2e-keys kay's /keys/query gets ann's device and its Ed25519 key through the gateway" \
        test -n "$k1" -a "$(ed "device @ann:another.test ANNDEVONE" "$tmp/kay1")" = "$k1"

    # two claims: the one-time key, then the fallback key
    run kay2 mk kay claim:@ann:another.test:ANNDEVONE claim:@ann:another.test:ANNDEVONE
    check "e2e-keys kay's first /keys/claim gets ann's one-time key" \
        has "$tmp/kay2" '^claimed ANNDEVONE signed_curve25519:[^ ]+ fallback=0$'
    check "e2e-keys the second claim gets her fallback key" \
        has "$tmp/kay2" '^claimed ANNDEVONE signed_curve25519:[^ ]+ fallback=1$'

    # a second device of ann's: Synapse, which tracks her list since it
    # shares a room with her, learns of it by m.device_list_update
    run ann2 xk ann@another.test secret-ann/e2e2 register:ANNDEVTWO upload:2
    check "e2e-keys ann's second device uploads its keys" has "$tmp/ann2" '^count 2 '
    k2=$(ed "count 2" "$tmp/ann2")
    ok2=0
    for _ in $(seq 15); do
        run kay3 mk kay query:@ann:another.test
        [ "$(ed "device @ann:another.test ANNDEVTWO" "$tmp/kay3")" = "$k2" ] && { ok2=1; break; }
        sleep 2
    done
    check "e2e-keys Synapse lists ann's second device (m.device_list_update)" test "$ok2" = 1 -a -n "$k2"
    check "e2e-keys and still the first" has "$tmp/kay3" '^devices @ann:another.test ANNDEVONE,ANNDEVTWO$'

    # the other way: kay's device keys and a one-time key of his, through
    # the gateway's own federation requests
    run kay4 mk kay upload:2
    kk=$(ed "uploaded" "$tmp/kay4")
    kdev=$(sed -n 's/^uploaded \([^ ]*\) .*/\1/p' "$tmp/kay4")
    run ann3 xk ann@another.test secret-ann/e2e2 register:ANNDEVTWO query:@kay:synapse.test,@ann:another.test \
        "claim:@kay:synapse.test:${kdev:-none}"
    check "e2e-keys ann's <keys-query/> gets kay's device keys from synapse.test, fresh" \
        has "$tmp/ann3" "^user @kay:synapse.test stream=[0-9]+ fresh=1 devices=.*${kdev:-none}"
    check "e2e-keys kay's Ed25519 key as he uploaded it" \
        test -n "$kk" -a "$(ed "device @kay:synapse.test ${kdev:-none}" "$tmp/ann3")" = "$kk"
    check "e2e-keys ann's own user from the gateway's tables: both devices" \
        has "$tmp/ann3" '^user @ann:another.test stream=[0-9]+ fresh=1 devices=ANNDEVONE,ANNDEVTWO'
    check "e2e-keys ann's <keys-claim/> gets one of kay's one-time keys over federation" \
        has "$tmp/ann3" "^claimed ${kdev:-none} signed_curve25519:[^ ]+ fallback=0$"

    # cross-signing: master and self-signing keys, the device keys signed
    # again; Synapse gets the master key (m.signing_key_update, /user/devices)
    run ann4 xk ann@another.test secret-ann/e2e1 register:ANNDEVONE upload:1 signing
    master=$(sed -n 's/^signing master=\([^ ]*\) .*/\1/p' "$tmp/ann4")
    check "e2e-keys <signing-keys/> takes ann's master and self-signing keys" test -n "$master"
    okm=0
    for _ in $(seq 15); do
        run kay5 mk kay query:@ann:another.test
        has "$tmp/kay5" "^master @ann:another.test $(re "${master:-none}")$" && { okm=1; break; }
        sleep 2
    done
    check "e2e-keys Synapse has ann's master key" test "$okm" = 1
fi
