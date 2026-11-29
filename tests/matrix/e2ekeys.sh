# tests/matrix.sh's end-to-end keys block (e2e-keys), sourced after
# scenarios.sh, calls.sh and media.sh (their functions and variables:
# check, has, run, rx, want, compose, ANN, GW, tmp). ann's devices speak
# https://ns.another.im/megolm/0 (xmppkeys.py: their keys made with
# vodozemac as libtacky makes them, published in ann's PEP: the device
# item, the pool of one-time keys, the cross-signing item); the gateway
# holds none of them and reads them from there. kay on synapse.test asks
# Synapse for them (mxkeys.py: the client API's /keys/query and
# /keys/claim), which Synapse gets from the gateway over federation
# (/user/devices, /user/keys/query, /user/keys/claim, m.device_list_update,
# m.signing_key_update); ann asks the gateway for kay's (his node's items
# at kay%synapse.test@G, <claim/> there) and claims her own through the
# server (mod_megolm). MATRIX_ONLY=e2e-keys (or keys) runs it alone.

if want e2e-keys || want keys; then
    set +e
    KAY=kay%synapse.test@$GW
    xk() { compose exec -T client python3 /rig/xmppkeys.py "$@"; }
    mk() { compose exec -T client python3 /rig/mxkeys.py "$@"; }
    ed() { sed -n "s/.*$1.* ed25519=\([^ ]*\).*/\1/p" "$2" | head -1; }
    devof() { sed -n 's/^device \([A-Z2-7]*\) .*/\1/p' "$1" | head -1; }

    # kay's direct chat with ann: the room that makes synapse.test a server
    # ann's device-list changes go to
    run kay0 mx kay dm:@ann:another.test send:dm:keys-hello "expect:dm:membership=join state_key=@ann:another.test:30"
    check "e2e-keys kay's direct chat with ann is up" has "$tmp/kay0" "membership=join"

    # ann's first device: its item and one pool key in her PEP
    run ann1 xk ann@another.test secret-ann/e2e1 publish:1
    check "e2e-keys ann's device publishes its item and pool (§1.2's id, her §1.1 user id)" \
        has "$tmp/ann1" '^device [A-Z2-7]{16} @ann:another.test ed25519='
    d1=$(devof "$tmp/ann1")
    k1=$(ed "device $d1" "$tmp/ann1")

    # Synapse asks for them over federation (it tracks ann since the chat)
    ok1=0
    for _ in $(seq 15); do
        run kay1 mk kay query:@ann:another.test
        [ -n "$k1" ] && [ "$(ed "device @ann:another.test $d1" "$tmp/kay1")" = "$k1" ] && { ok1=1; break; }
        sleep 2
    done
    check "e2e-keys kay's /keys/query gets ann's device and its Ed25519 key from her PEP through the gateway" \
        test "$ok1" = 1

    # two claims: the pool's key (retracted from her PEP), then the fallback key
    run kay2 mk kay claim:@ann:another.test:${d1:-none} claim:@ann:another.test:${d1:-none}
    check "e2e-keys kay's first /keys/claim gets ann's one-time key" \
        has "$tmp/kay2" "^claimed ${d1:-none} signed_curve25519:[^ ]+ fallback=0$"
    check "e2e-keys the second claim gets her fallback key" \
        has "$tmp/kay2" "^claimed ${d1:-none} signed_curve25519:[^ ]+ fallback=1$"

    # a second device of ann's, two pool keys; one claimed by ann's own
    # server (an XMPP peer's claim, mod_megolm), the pool item gone after it
    run ann2 xk ann@another.test secret-ann/e2e2 publish:2
    d2=$(devof "$tmp/ann2")
    k2=$(ed "device $d2" "$tmp/ann2")
    run ann2c xk ann@another.test secret-ann/e2e3 "claim:@ann:another.test:${d2:-none}" "claim:@ann:another.test:NOSUCHDEVICE"
    check "e2e-keys the server's <claim/> gives a pool key of ann's second device" \
        has "$tmp/ann2c" "^claimed ${d2:-none} signed_curve25519:[^ ]+ fallback=0$"
    check "e2e-keys a device that is not there: <missing/>" has "$tmp/ann2c" "^missing NOSUCHDEVICE$"
    ok2=0
    for _ in $(seq 15); do
        run kay3 mk kay query:@ann:another.test
        [ -n "$k2" ] && [ "$(ed "device @ann:another.test $d2" "$tmp/kay3")" = "$k2" ] && { ok2=1; break; }
        sleep 2
    done
    check "e2e-keys Synapse lists ann's second device (m.device_list_update from her node's change)" test "$ok2" = 1
    check "e2e-keys and still the first" has "$tmp/kay3" "^devices @ann:another.test .*${d1:-none}"

    # the other way: kay's device keys and a one-time key of his, through
    # the gateway's own federation requests
    run kay4 mk kay upload:2
    kk=$(ed "uploaded" "$tmp/kay4")
    kdev=$(sed -n 's/^uploaded \([^ ]*\) .*/\1/p' "$tmp/kay4")
    run ann3 xk ann@another.test secret-ann/e2e4 query:@kay:synapse.test,@ann:another.test \
        "claim:@kay:synapse.test:${kdev:-none}"
    check "e2e-keys ann reads kay's node at the gateway: his device from synapse.test" \
        has "$tmp/ann3" "^user @kay:synapse.test devices=.*${kdev:-none}"
    check "e2e-keys kay's Ed25519 key as he uploaded it" \
        test -n "$kk" -a "$(ed "device @kay:synapse.test ${kdev:-none}" "$tmp/ann3")" = "$kk"
    check "e2e-keys ann's own node (PEP): both devices" \
        has "$tmp/ann3" "^user @ann:another.test devices=.*${d1:-none}"
    check "e2e-keys ann's <claim/> to kay's JID gets one of his one-time keys over federation" \
        has "$tmp/ann3" "^claimed ${kdev:-none} signed_curve25519:[^ ]+ fallback=0$"

    # cross-signing: the item, the device item signed again; Synapse gets
    # the master key (m.signing_key_update, /user/devices)
    run ann4 xk ann@another.test secret-ann/e2e5 publish:0 signing
    master=$(sed -n 's/^signing master=\([^ ]*\).*/\1/p' "$tmp/ann4")
    check "e2e-keys ann publishes her cross-signing item" test -n "$master"
    okm=0
    for _ in $(seq 15); do
        run kay5 mk kay query:@ann:another.test
        has "$tmp/kay5" "^master @ann:another.test $(re "${master:-none}")$" && { okm=1; break; }
        sleep 2
    done
    check "e2e-keys Synapse has ann's master key" test "$okm" = 1

    # a device retracted: Synapse drops it (m.device_list_update deleted)
    run ann5 xk ann@another.test secret-ann/e2e2 "retract:${d2:-none}"
    gone=0
    for _ in $(seq 15); do
        run kay6 mk kay query:@ann:another.test
        has "$tmp/kay6" "^devices @ann:another.test " && ! grep -q "device @ann:another.test ${d2:-none} " "$tmp/kay6" \
            && { gone=1; break; }
        sleep 2
    done
    check "e2e-keys ann's device retracted from her node is gone for Synapse" test "$gone" = 1 -a "$ok2" = 1
fi
