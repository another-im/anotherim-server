# tests/matrix.sh's audit2 block (MATRIX_ONLY=audit2), sourced before
# fedauth.sh (the functions and variables of scenarios.sh: check, has, run,
# rx, bg, want, re, logged, compose, ctl, mx, xmpp, ANN, tmp). The second
# audit's logic fixes (AUDIT2-L) a rig can show:
#  L2  ann writes to gil, ejabberd restarts (the rooms' id maps are gone),
#      then her XEP-0308 correction and XEP-0444 reaction of that earlier
#      message: gil gets an m.replace and an m.reaction of the same event
#  L1  synapse.test is down longer than an EDU transaction's tries: ann's
#      device's <to-device/> for bob's device is held, not dropped, and
#      reaches bob once his server is back (the retry and back-off are
#      shortened through erl_call: persistent_term limits of
#      mod_matrix_gw_s2s, put back after)

if want audit2; then
    set +e
    GIL="gil%synapse.test@$GW"
    # erl EXPR: EXPR evaluated in ejabberd's node
    erl() {
        compose exec -T ejabberd sh -c \
            'printf "%s\n" "$1" | "$(ls /opt/ejabberd-26.09/erts-*/bin/erl_call | head -1)" -sname ejabberd@localhost -c "$(cat /opt/ejabberd/.erlang.cookie)" -e' \
            sh "$1"
    }

    # ---- L2: a correction and a reaction of a message from before a restart
    bg a2q xmpp $ANN "send:$GIL:meet-at-5" "expect:type=chat from=$GIL.* body=ok-gil:60"
    run a2g mx gil accept:30 history:invited "expect:invited:body=meet-at-5:30" send:invited:ok-gil
    wait
    annid=$(sed -n 's/^sent //p' "$tmp/a2q" | head -1)
    m5=$(sed -n 's/.*body=meet-at-5 .*id=\([^ ]*\)$/\1/p' "$tmp/a2g" | head -1)
    check "audit2 L2 ann's message reaches gil (its XMPP id ${annid:-?}, event ${m5:-?})" \
        sh -c "[ -n '$annid' ] && [ -n '$m5' ]"
    compose restart -t 30 ejabberd >/dev/null 2>&1
    for _ in $(seq 60); do ctl status >/dev/null 2>&1 && break; sleep 1; done
    sleep 3
    run a2q2 xmpp $ANN "correct:$GIL:${annid:-none}:meet-at-6" sleep:1 "react:$GIL:${annid:-none}:👍" sleep:2
    run a2g2 mx gil "expect:invited:relates=m.replace:$(re "${m5:-none}") new=meet-at-6:30" \
        "expect:invited:m.reaction from=@ann:another.test relates=m.annotation:$(re "${m5:-none}") key=👍:30"
    check "audit2 L2 after a restart ann's correction is gil's m.replace of her earlier message" \
        has "$tmp/a2g2" "relates=m.replace:$(re "${m5:-none}") new=meet-at-6"
    check "audit2 L2 and her reaction to it his m.reaction of it" \
        has "$tmp/a2g2" "m.reaction from=@ann:another.test relates=m.annotation:$(re "${m5:-none}")"

    # ---- L1: a to-device EDU outlives its tries while synapse.test is down
    mxt() { compose exec -T client python3 /rig/mxtodevice.py "$@"; }
    ANNDEV=RIGDEVANNL1
    ANNL1="ann@another.test secret-ann/l1rig"
    run a1b0 mxt bob whoami
    bobdev=$(sed -n 's/^device //p' "$tmp/a1b0")
    erl 'persistent_term:put({mod_matrix_gw_s2s, limit, edu_retry_ms}, 1000), persistent_term:put({mod_matrix_gw_s2s, limit, edu_backoff_min}, 5000).' \
        > "$tmp/a1erl" 2>&1
    check "audit2 L1 the EDU retries shortened in ejabberd's node (erl_call)" has "$tmp/a1erl" "ok"
    compose stop -t 10 synapse >/dev/null 2>&1
    run a1 xmpp $ANNL1 "device:$ANNDEV" \
        "todevice:m.dummy:l1-$$:${bobdev:-NONE}:@bob:synapse.test {\"x\":\"held-key\"}" sleep:2
    check "audit2 L1 ann's <to-device/> taken while synapse.test is down" has "$tmp/a1" "^to-device result"
    check "audit2 L1 out of tries, the EDUs are held, not dropped" logged 'EDUs held' 'synapse.test'
    sleep 5
    compose start synapse >/dev/null 2>&1
    # its client API up again before bob's device syncs
    for _ in $(seq 60); do
        compose exec -T client python3 -c 'import urllib.request; urllib.request.urlopen("http://synapse.test:8008/_matrix/client/versions", timeout=3)' \
            >/dev/null 2>&1 && break
        sleep 2
    done
    run a1b mxt bob "expect-todevice:^todevice m.dummy from=@ann:another.test content=.*held-key:150"
    check "audit2 L1 bob's device gets it once his server is back" \
        has "$tmp/a1b" "^todevice m.dummy from=@ann:another.test content=.*held-key"
    [ "${VERBOSE:-0}" = 1 ] && sed 's/^/  [a1b.err] /' "$tmp/a1b.err"
    check "audit2 L1 the gateway says the server takes EDUs again" logged 'takes EDUs again' 'synapse.test'
    erl 'persistent_term:erase({mod_matrix_gw_s2s, limit, edu_retry_ms}), persistent_term:erase({mod_matrix_gw_s2s, limit, edu_backoff_min}).' \
        >/dev/null 2>&1
fi
