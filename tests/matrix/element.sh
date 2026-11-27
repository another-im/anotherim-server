# tests/matrix.sh's Element block (MATRIX_ONLY=element, run only when named),
# sourced after scenarios.sh (check, has, run, want, compose, ctl, GW, tmp):
# Element Web, a pinned release in headless Chromium under Playwright
# (tests/matrix/element.Dockerfile, the `element` container), signed in as
# elle on synapse.test through its own login form, against dora's REAL
# libtacky device (tests/matrix/device.tcl in the `device` container) on
# another.test. What Element SHOWS is checked: a message reads as text, not
# "Unable to decrypt". ELEMENT_ONLY="1 2" runs only those scenarios' checks.
# A failing Element step leaves a screenshot and the page's console in
# ELEMENT_SHOTS (default state/another.test/element-shots).
#
#  1. Element signs in through its form (a new account), and a second run of
#     the same browser profile finds the session it kept (one device)
#  2. a room on synapse.test that Element makes encrypted, dora invited: her
#     device joins, and both ways every message is Megolm and reads
#  3. a room HOSTED BY US: dora's device makes #elsafe%another.test@GW,
#     turns encryption on and invites elle; Element accepts in its room view
#     and both ways read; Element's crypto and composer say encrypted
#  4. elle's second session (a new Element device) decrypts dora's next
#     message in both rooms
#  5. elle leaves our room: dora's device sees her gone

if [[ " ${MATRIX_ONLY:-} " == *" element "* ]]; then
    set +e
    DORAM=@dora:another.test
    ELLE=elle%synapse.test@$GW
    ELLEM=@elle:synapse.test
    dev() { compose exec -T device tclsh9.0 /rig/device.tcl "$@" 2>&1 | grep -v "^Error: executing"; }
    el() { compose exec -T element node /rig/element.mjs "$@" 2>&1; }
    esc() { [ -z "${ELEMENT_ONLY:-}" ] || [[ " $ELEMENT_ONLY " == *" $1 "* ]]; }
    eck() { local n=$1; shift; esc "$n" && check "element $n $1" "${@:2}"; }
    val() { sed -n "$2" "$1" | head -1; }
    # members_until FILE yes|no: dora's device's members of `room`, asked
    # every 5 s for up to a minute until elle is (yes) or is not (no) among them
    members_until() {
        local i
        for i in $(seq 12); do
            dev dora1 "members:room" > "$1" 2>&1
            if grep -q "^member $ELLEM " "$1"; then [ "$2" = yes ] && return; else [ "$2" = no ] && grep -q '^member ' "$1" && return; fi
            sleep 5
        done
    }

    ctl register dora "$DOMAIN" secret-dora >/dev/null 2>&1
    run e0 dev dora1 up:120

    # ---- 1. Element signs in
    run e1 el elle up
    run e1b el elle up
    elle1=$(val "$tmp/e1" 's/^up user=[^ ]* device=\([^ ]*\) .*/\1/p')
    eck 1 "dora's device is up on another.test" has "$tmp/e0" '^up device=[A-Z]+ '
    eck 1 "Element Web signs elle in on synapse.test through its login form" has "$tmp/e1" "^up user=$ELLEM device=[A-Za-z0-9]+ .*login=form"
    eck 1 "the browser profile keeps the session: the next run is the same device" \
        sh -c "[ -n '$elle1' ] && grep -q '^up user=$ELLEM device=$elle1 .*login=kept' '$tmp/e1b'"

    # ---- 2. Element's encrypted room on synapse.test, dora invited
    run e2 el elle create:elleroom "invite:elleroom:$DORAM"
    room2=$(val "$tmp/e2" 's/^room //p')
    run e2d dev dora1 invites:90 encrypted:room:60 "state:room"
    eck 2 "Element makes an encrypted room and invites dora" sh -c "[ -n '$room2' ] && grep -q '^invite ok' '$tmp/e2'"
    eck 2 "the invite reaches dora's device and it joins; it sees the room encrypted" \
        sh -c "grep -q '^invited ' '$tmp/e2d' && grep -q '^state encrypted=1 .*direct=0' '$tmp/e2d'"
    run e2b dev dora1 sleep:5 "send:room:hello-elle-from-dora"
    run e2c el elle "expect:elleroom:hello-elle-from-dora:90" state:elleroom
    eck 2 "Element shows dora's message decrypted (Megolm, her key over Olm through the gateway)" \
        has "$tmp/e2c" '^seen body=hello-elle-from-dora shown=decrypted enc=megolm '
    eck 2 "Element's crypto and composer say the room is encrypted" has "$tmp/e2c" '^state encrypted=1 '
    run e2e el elle "send:elleroom:hello-dora-from-elle"
    run e2f dev dora1 "expect:room:body=hello-dora-from-elle .*enc=matrix:90"
    eck 2 "Element's message reads on dora's device (enc=matrix)" has "$tmp/e2f" 'body=hello-dora-from-elle .*enc=matrix'
    eck 2 "Element sent it encrypted" has "$tmp/e2e" '^sent event=.* enc=megolm'
    room2j=$(val "$tmp/e2d" 's/^invited //p')

    # ---- 3. a room hosted by us, made from dora's device, Element invited
    ES="#elsafe%another.test@$GW"
    run e3 dev dora1 "join:$ES:dora" "setenc:room" "encrypted:room:30" "state:room" "invite:room:$ELLE"
    eck 3 "dora's device makes #elsafe on the gateway, encrypted (room id of another.test)" \
        sh -c "grep -q '^join ok' '$tmp/e3' && grep -q '^state encrypted=1 room=![^ ]*:another.test' '$tmp/e3'"
    run e3b el elle accept:90:ours state:ours
    eck 3 "Element gets the invite over federation and joins with its Accept button" has "$tmp/e3b" '^joined !.*:another.test'
    eck 3 "Element's crypto and composer say our room is encrypted" has "$tmp/e3b" '^state encrypted=1 '
    run e3c dev dora1 sleep:5 "send:room:hello-ours-from-dora"
    run e3d el elle "expect:ours:hello-ours-from-dora:90"
    eck 3 "Element shows dora's message in our room decrypted (Megolm)" \
        has "$tmp/e3d" '^seen body=hello-ours-from-dora shown=decrypted enc=megolm '
    run e3e el elle "send:ours:hello-ours-from-elle"
    run e3f dev dora1 "expect:room:body=hello-ours-from-elle .*enc=matrix:90"
    eck 3 "Element's message in our room reads on dora's device" has "$tmp/e3f" 'body=hello-ours-from-elle .*enc=matrix'
    members_until "$tmp/e3g" yes
    eck 3 "dora's device lists elle as a member of our room" has "$tmp/e3g" "^member $ELLEM "

    # ---- 4. elle's second Element session: a new device gets the next key
    run e4 el elle@2 up
    elle2=$(val "$tmp/e4" 's/^up user=[^ ]* device=\([^ ]*\) .*/\1/p')
    eck 4 "a second Element session of elle signs in (a new device)" \
        sh -c "[ -n '$elle2' ] && [ '$elle2' != '$elle1' ]"
    run e4b dev dora1 sleep:8 "send:room:for-elle-second-session"
    run e4c el elle@2 "expect:ours:for-elle-second-session:90"
    eck 4 "Element's new session shows dora's next message in our room decrypted" \
        has "$tmp/e4c" '^seen body=for-elle-second-session shown=decrypted enc=megolm '
    if [ -n "$room2j" ]; then
        run e4d dev dora1 "send:$room2j?join:for-elle2-in-elleroom"
        run e4e el elle@2 "expect:elleroom:for-elle2-in-elleroom:90"
        eck 4 "and in Element's own room" has "$tmp/e4e" '^seen body=for-elle2-in-elleroom shown=decrypted enc=megolm '
    else
        eck 4 "and in Element's own room" false
    fi

    # ---- 5. elle leaves our room
    run e5 el elle leave:ours
    members_until "$tmp/e5b" no
    run e5c compose exec -T client python3 /rig/xmppe2e.py dora@another.test secret-dora/ri \
        "iq:$ES:get:<room-info xmlns='https://ns.another.im/matrix-e2e/0'/>"
    eck 5 "the gateway's <room-info/> has elle's leave" sh -c "grep -q '^iq result room-info' '$tmp/e5c' &&
        { grep -q 'member=$ELLEM:leave' '$tmp/e5c' || ! grep -q 'member=$ELLEM:' '$tmp/e5c'; }"
    eck 5 "Element leaves our room; dora's device no longer lists her" \
        sh -c "grep -q '^left ' '$tmp/e5' && grep -q '^member ' '$tmp/e5b' && ! grep -q '^member $ELLEM ' '$tmp/e5b'"

    if [ "$fail" != 0 ]; then
        echo "--- Element evidence in ${ELEMENT_SHOTS:-the shots directory}:"
        ls "${ELEMENT_SHOTS:-/nonexistent}" 2>/dev/null | tail -20
        echo "--- device dora1 (tail):"
        compose exec -T device sh -c "tail -n 40 /scratch/dora1/device.log" 2>/dev/null
    fi
fi
