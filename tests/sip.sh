#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# Telephone calls with sound, both ways, on a deployment made by make env:
# libtacky's client on one side, on the other an Asterisk that plays the
# telephone company (tests/sip/). All in one network with no way out, so
# nothing here needs the internet, or could reach a telephone.
#
#   tests/sip.sh [ejabberd|prosody|openfire]      IMAGE, APUSHD_IMAGE, SIP_IMAGE
#
# LIBTACKY names a libtacky tree with its client built (dist/, _build/ext),
# DEVICE_IMAGE the image it was built in. CASES="out in ..." runs those alone
# (all: ask out in ends people devices digits hold lan switch tls address kills; and "long",
# only when it is named: calls of six minutes, and a gateway that dies, 13 min). SUBNET
# (10.98.77) and DOMAIN, COMPOSE_PROJECT_NAME place the run; KEEP=1 leaves it.
# OLD_SIP_IMAGE, the last release's: the deployment starts on it, and before
# all else is taken to SIP_IMAGE in the middle of a call, back, and to it again.
#
# OUTSIDE=<this host's address>: as a deployment in the world: the sound's ports
# published on the host, the company and the phone on the host itself, which
# reach the gateway by the host's address alone. The company sends its sound
# where the SDP says, not where ours comes from. HOSTNAME_IN is the host as a
# container reaches it (podman: 169.254.1.2); the company names that address as
# its own, since the host's leads back into a rootless engine.
#
# Sound: the client's microphone is 440 Hz, the company plays 1000 Hz. What the
# company hears is recorded and must be 440 Hz; what the client hears is its
# level, which must fall to nothing when the company falls silent.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
. "$here/sip/calls.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-phone-$SERVER.test} IP=127.0.0.1 SUBNET=${SUBNET:-10.98.77}
LIBTACKY=${LIBTACKY:?a libtacky tree with dist/ and _build/ext built}
DEVICE_IMAGE=${DEVICE_IMAGE:-localhost/libtacky-build:linux}
OPERATOR_IMAGE=${OPERATOR_IMAGE:-localhost/anotherim-sip-operator:1}
CASES=${OLD_SIP_IMAGE:+renew }${CASES:-ask out in ends people devices digits hold lan switch tls address kills}
project anotherim-sip-$SERVER
state=$root/state/$DOMAIN
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
id() { compose ps -aq "$1"; }
c() { local cmd=$1; shift; xmpp_client "container:$(id "$SERVER")" "$cmd" localhost 5223 "$@" 2>&1 || true; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
project_free
on_exit cleanup
wipe

"$ENGINE" image exists "$OPERATOR_IMAGE" 2>/dev/null || "$ENGINE" image inspect "$OPERATOR_IMAGE" >/dev/null 2>&1 ||
    "$ENGINE" build --ulimit nofile=1024:4096 -t "$OPERATOR_IMAGE" -f tests/sip/operator.Dockerfile tests/sip >/dev/null

case $SERVER in
    ejabberd) settings=() overlay=
        account() { compose exec -T ejabberd ejabberdctl register "$1" "$DOMAIN" "secret-$1" >/dev/null; } ;;
    prosody) settings=(SERVER=prosody REGISTRATION_INTERVAL=infinity) overlay=tests/compose.prosody.yaml:
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            c invitereg "$DOMAIN" "$1" "secret-$1" "$t" >/dev/null
        } ;;
    openfire) settings=(SERVER=openfire) overlay=tests/compose.openfire.yaml:
        account() { compose exec -T openfire openfirectl register "$1" "secret-$1" >/dev/null; } ;;
    *) echo "tests/sip.sh: no server is called $SERVER"; exit 2 ;;
esac

# the deployment, its files and the rig's: menv SETTING...
hostname=${HOSTNAME_IN:-169.254.1.2}
menv() {
    mk env IP=$IP "${settings[@]}" IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}" SIP_IMAGE="${gateway:-${SIP_IMAGE:?}}" SIP_IP=${OUTSIDE:-$SUBNET.50} ${OUTSIDE:+SIP_RTP_PORTS=${PORTS:-30440-30459}} "$@" 2>&1 | grep -i 'telephone\|error' | sed 's/^/      /' || true
    # (the company played here is a container beside the gateway, or the host)
    ! grep -q '^WITH_SIP=1' "$state/compose.env" || grep -qx SIP_NEAR=1 "$state/sip/env" || echo SIP_NEAR=1 >> "$state/sip/env"
    # (the logs in files: under load journald drops lines, and checks read them)
    local sip= ; ! grep -q '^WITH_SIP=1' "$state/compose.env" || sip="  sip: {networks: {default: {ipv4_address: $SUBNET.50}}, logging: {driver: $RIG_LOG}}"
    [ -z "${OUTSIDE:-}" ] || { outside_yaml "$sip"; return; }
    cat > "$state/rig.yaml" <<YAML
networks:
  default: {internal: true, ipam: {config: [{subnet: $SUBNET.0/24}]}}
services:
  # (its domain is its name here, for clients that ask DNS)
  $SERVER: {networks: {default: {aliases: ["$DOMAIN"]}}$( [ $SERVER != ejabberd ] || echo ', ports: !reset []')}
$sip
  operator:
    image: $OPERATOR_IMAGE
    networks: {default: {ipv4_address: $SUBNET.60}}
    volumes: ["$root/tests/sip/tone.py:/tone.py:ro,z", "$state/optls:/optls:ro,z"]
  device:
    image: $DEVICE_IMAGE
    command: [sleep, infinity]
    init: true
    environment: {HOME: /tmp, SERVER: "$SERVER", CA: /ca.pem}
    volumes: ["$LIBTACKY:/src:ro", "$root/tests/sip:/rig:ro,z", "$state/rigca/ca.pem:/ca.pem:ro,z"]
YAML
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$overlay$(tests/noports.sh "$state"):$state/rig.yaml
}
# make up in the running rig; the company forgets a registration that was the last container's
up() { ast 'database deltree registrar' >/dev/null; mk up >/dev/null 2>&1; }
back() { wait_for 60 connected && wait_for 60 registered && sleep 2; }      # the gateway is whole again
outside_yaml() {
    cat > "$state/rig.yaml" <<YAML
networks:
  default: {ipam: {config: [{subnet: $SUBNET.0/24}]}}
services:
  $SERVER: {networks: {default: {aliases: ["$DOMAIN"]}}, ports: !override ["127.0.0.1:30490:5222"]}
$1
  operator:
    image: $OPERATOR_IMAGE
    network_mode: host
    volumes: ["$root/tests/sip/tone.py:/tone.py:ro,z", "$state/optls:/optls:ro,z"]
    command: [sh, -c, "cd /etc/asterisk; sed -i 's/^rtp_symmetric=yes/rtp_symmetric=no/; s/:5060/:30491/; s/^direct_media=no/&\\\\nmedia_address=$hostname/; s/^protocol=udp/&\\\\nexternal_signaling_address=$hostname\\\\nlocal_net=127.0.0.0\\\\/8/' pjsip.conf; printf '[general]\\\\nrtpstart=30460\\\\nrtpend=30479\\\\n' > rtp.conf; exec asterisk -f -vvv"]
  device:
    image: $DEVICE_IMAGE
    network_mode: host
    command: [sleep, infinity]
    init: true
    environment: {HOME: /tmp, SERVER: 127.0.0.1, PORT: "30490", CA: /ca.pem}
    volumes: ["$LIBTACKY:/src:ro", "$root/tests/sip:/rig:ro,z", "$state/rigca/ca.pem:/ca.pem:ro,z"]
YAML
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$overlay$state/rig.yaml
}
people() {   # people LINE...: the table, and the gateway has read it
    printf '%s\n' "$@" > "$state/sip/table/people"; sleep 2.5
}
table=("alice@$DOMAIN +37251234567 +372 2 60" "bob@$DOMAIN +37251234568 - 1 60")

connected() { [ "$(links "$(id "$SERVER")")" -ge 2 ]; }

mkdir -p "$state/optls"
gateway=${OLD_SIP_IMAGE:-}
export -n SIP_IMAGE     # (compose takes it from the environment before compose.env)
menv WITH_SIP=1 SIP_TRUNK=$([ -n "${OUTSIDE:-}" ] && echo $hostname:30491 || echo operator) SIP_USER=trunkuser SIP_PASSWORD='op3rator&<secret>' SIP_TRANSPORT=udp
authority "$state/rigca" "$DOMAIN" "DNS:$DOMAIN,DNS:conference.$DOMAIN,DNS:push.$DOMAIN,DNS:upload.$DOMAIN"
mkdir -p "$state/certs"; cat "$state"/rigca/cert.pem "$state"/rigca/key.pem > "$state/certs/server.pem"; chmod 0644 "$state/certs/server.pem"
mk up >/dev/null 2>&1 || { echo "make up failed"; mk up 2>&1 | tail -5; compose ps -a; exit 1; }
wait_for 240 connected || { echo "FAIL  the parts did not connect"; compose ps -a; for s in $SERVER sip; do compose logs --tail 15 $s 2>&1 | cut -c1-200; done; exit 1; }
check "registered at the company" wait_for 40 registered
[ -z "$gateway" ] || check "the gateway is $gateway" [ "$("$ENGINE" inspect -f '{{.Image}}' "$(id sip)")" = "$("$ENGINE" image inspect -f '{{.Id}}' "$gateway")" ]
for u in alice bob; do wait_for 60 account $u || true; done
for d in "phone alice" "laptop alice" "bobs bob"; do
    serve $d || { echo "FAIL  $d does not sign in"; "$ENGINE" exec "$(id device)" tail -20 "/tmp/${d%% *}.log"; exit 1; }
done
people "${table[@]}"
# (what each person does once, with the gateway's question; bob's part is the case ask)
wait_for 15 dev phone asked 1 >/dev/null || true; dev phone approve "sip.$DOMAIN" >/dev/null
has_word_ask() { case " $CASES " in *" ask "*) return 0 ;; esac; return 1; }
has_word_ask || dev bobs approve "sip.$DOMAIN" >/dev/null

case_ask() {     # an app that lets no stranger ring, and the gateway's question
    check "ask: the gateway asks bob to be a contact" eval 'dev bobs asked 20 | grep -F "sip.$DOMAIN" >/dev/null'
    dev bobs forget >/dev/null; company_calls +37251234568
    check "ask: not answered yet: our app lets a caller nobody knows not ring" eval '! ends bobs Incoming 6'
    check "ask: and the caller hears no answer in the end" wait_for 60 result "NOANSWER [0-9]*"
    op cat /tmp/results | sed 's/^/      /'
    check "ask: the operator reads why" eval 'compose logs sip 2>&1 | grep "no device rang" >/dev/null'
    serve bobs2 bob
    check "ask: at his next sign-in he is asked again" eval 'dev bobs2 asked 20 | grep -F "sip.$DOMAIN" >/dev/null'
    dev bobs approve "sip.$DOMAIN" >/dev/null; sleep 2
    dev bobs forget >/dev/null; company_calls +37251234568
    check "ask: he accepted: the next caller rings" eval 'ends bobs Incoming 15 | grep -F "+3725559999@sip.$DOMAIN" >/dev/null'
    check "ask: on his other device too" ends bobs2 Incoming
    dev bobs reject >/dev/null; over ask
    "$ENGINE" restart -t 15 "$(id sip)" >/dev/null; wait_for 60 registered || true; sleep 3
    serve bobs3 bob
    check "ask: accepted once, he is not asked after a restart" eval '! dev bobs3 asked 6'
    "$ENGINE" exec "$(id device)" pkill -f "serve bobs[23]" || true
}
case_out() {
    local n; n=$(number 0001)
    dev phone contact "$n" >/dev/null
    check "out: a number as a contact shows the call button" dev phone callable "$n" 15
    dev phone forget >/dev/null; dev phone call "$n" >/dev/null
    check "out: it rings" ends phone Ringing
    check "out: the company answers, and the call is up" ends phone Active 20
    both_ways out phone
    check "out: the company was told her number" eval 'op tail -1 /tmp/called | grep "+37251234567$" >/dev/null'
    dev phone mute 1 >/dev/null; sleep 6   # the recording is written two seconds at a time
    check "out: she mutes herself: the company hears nothing" company_hears_nothing
    dev phone mute 0 >/dev/null; sleep 4
    check "out: and again something" company_hears
    # the company falls silent, in the running call
    ast "channel redirect $(ast 'core show channels concise' | sed -n 's/^\(PJSIP[^!]*\)!.*/\1/p' | head -1) quiet,s,1" >/dev/null; sleep 2
    check "out: the company falls silent: she hears nothing" hears_nothing phone
    dev phone hangup >/dev/null
    check "out: she hangs up" ends phone Ended
    over out
}
case_in() {
    dev phone forget >/dev/null; dev laptop forget >/dev/null
    company_calls +37251234567
    check "in: her phone rings, from the caller's number" eval 'ends phone Incoming 15 | grep -F "+3725559999@sip.$DOMAIN" >/dev/null'
    check "in: her laptop too" ends laptop Incoming
    dev phone accept >/dev/null
    check "in: she answers, and the call is up" ends phone Active 20
    check "in: the laptop stops ringing" eval 'ends laptop Ended 10 || ends laptop Missed 1'
    both_ways in phone
    dev phone hangup >/dev/null
    check "in: she hangs up" ends phone Ended
    over in
    # the company hangs up
    dev phone forget >/dev/null; company_calls 37251234567
    ends phone Incoming 15 >/dev/null || true; dev phone accept >/dev/null
    check "in: again, the number without its +" ends phone Active 20
    ast "channel request hangup all" >/dev/null
    check "in: the company hangs up: her phone hears of it" ends phone Ended
}
case_ends() {
    local n want
    dev phone forget >/dev/null
    for n in "0002 busy" "0004 [a-z]" "0005 declined"; do     # busy, no such number, refused
        dev phone forget >/dev/null; dev phone call "$(number "${n%% *}")" >/dev/null
        want=$(gone phone 15 || true)
        echo "      ${n%% *}: $want"
        check "ends: ${n%% *}: over within seconds, and not as an answered call" eval 'grep -qE "outcome (${n#* })" <<<"$want" && ! grep -q "outcome ended" <<<"$want"'
    done
    rings phone 0003
    check "ends: 0003 rings on" ends phone Ringing
    dev phone hangup >/dev/null
    over "ends: she gives up"
    rings phone 0007
    check "ends: 0007 answers" ends phone Active 20
    check "ends: and hangs up by itself: her phone hears of it" ends phone Ended 15
    dev phone forget >/dev/null; dev laptop forget >/dev/null; company_calls +37251234567
    ends phone Incoming 15 >/dev/null || true; dev phone reject >/dev/null
    check "ends: she refuses a call: the company is told" wait_for 10 result "\(BUSY 17\|BUSY 21\|CONGESTION 21\|CHANUNAVAIL 21\)"
    op cat /tmp/results | sed 's/^/      /'
    company_calls +37251234567
    ends phone Incoming 15 >/dev/null || true
    check "ends: nobody takes it: 45 s, then no answer" wait_for 60 result "NOANSWER [0-9]*"
    op cat /tmp/results | sed 's/^/      /'
    check "ends: her phone has a missed call" eval 'gone phone 10 | grep "outcome missed" >/dev/null'
    company_calls +37251230000
    check "ends: a number that is nobody's" wait_for 10 result "CHANUNAVAIL 1"
}
case_people() {
    dev bobs forget >/dev/null
    dev bobs call "$(number 0001)" >/dev/null
    check "people: bob may not call out, and is told" dev bobs said "may not call this number" 10
    check "people: his call is over" gone bobs 10
    dev phone forget >/dev/null; dev phone call "112@sip.$DOMAIN" >/dev/null
    check "people: 112: told that emergency numbers do not work" dev phone said "Emergency numbers do not work" 10
    dev phone forget >/dev/null; dev phone call "+4930123456@sip.$DOMAIN" >/dev/null
    check "people: another country is refused" dev phone said "may not call this number" 10
    check "people: the company heard of none of it" eval '! op grep -qE "^(112|\+4930123456)" /tmp/called'
    rings phone 0001; ends phone Active 20 >/dev/null || true
    people "alice@$DOMAIN +37251234567 +372 2 0" "${table[1]}"
    check "people: the day's minutes are up in a call: it ends" ends phone Ended 10
    check "people: and she is told why" dev phone said "minutes of today are used up" 5
    over people
    people "${table[@]}"
    dev bobs forget >/dev/null; company_calls +37251234568 "anonymous"
    check "people: bob is called, by a caller who hides" eval 'ends bobs Incoming 15 | grep -F "anonymous@sip.$DOMAIN" >/dev/null'
    dev bobs reject >/dev/null
    check "people: no whole number in the gateway's log" eval '! compose logs sip 2>&1 | grep -E "\+372[0-9]{8}|op3rator"'
}
case_devices() {    # two calls at once, two people at once
    dev phone forget >/dev/null; dev bobs forget >/dev/null
    dev phone call "$(number 0001)" >/dev/null; ends phone Active 20 >/dev/null || true
    company_calls +37251234568; ends bobs Incoming 15 >/dev/null || true; dev bobs accept >/dev/null
    check "devices: a second person's call beside hers" ends bobs Active 20
    check "devices: she hears" hears phone
    check "devices: he hears" hears bobs
    # she is in a call: a third is busy to its caller
    company_calls +37251234567
    check "devices: calling her now: busy, or it rings on her other device" eval 'wait_for 10 result "BUSY 17" || ends laptop Incoming 1'
    dev phone hangup >/dev/null; dev bobs hangup >/dev/null; ast "channel request hangup all" >/dev/null
    over devices
}
case_digits() {
    # (libtacky sends no digits: they go here the other way, from the company, and must not end or mute the call)
    rings phone 0008
    check "digits: a call in which the company sends digits stands" eval 'ends phone Active 20 && sleep 4 && ! ends phone Ended 1'
    dev phone hangup >/dev/null; over digits
}
case_hold() {
    rings phone 0001; ends phone Active 20 >/dev/null || true
    dev phone hold 1 >/dev/null; sleep 6
    check "hold: held, the company hears nothing" company_hears_nothing
    check "hold: and the call stands" eval '! ends phone Ended 1'
    dev phone hold 0 >/dev/null
    both_ways "hold: taken up again" phone
    dev phone hangup >/dev/null; over hold
}
case_lan() {
    check "lan: no way out of the network" eval '! op ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1'
    menv SIP_TRUNK=no-such-name.example; up
    check "lan: an operator's name nobody knows: after its two minutes the gateway stands and is connected" wait_for 150 connected
    sleep 3; rings phone 0001
    check "lan: a call then says why it does not work" dev phone said "cannot be reached" 45
    menv SIP_TRUNK=$SUBNET.60; up
    check "lan: a PBX by its address: registered" back
    rings phone 0001
    check "lan: and a call" ends phone Active 30
    dev phone hangup >/dev/null; menv SIP_TRUNK=operator; up; back
}
case_renew() {
    local was kept i n=0
    was=$("$ENGINE" inspect -f '{{.Id}} {{.State.StartedAt}}' "$(id $SERVER)"); kept=$(cksum "$state/sip/env" "$state/sip/table/people")
    for i in "$SIP_IMAGE" "$OLD_SIP_IMAGE" "$SIP_IMAGE"; do
        n=$((n + 1))
        rings phone 0001; check "renew $n: a call" ends phone Active 30
        gateway=$i; menv; up
        check "renew $n: to $i: the call ends for her" gone phone 60
        over "renew $n"
        check "renew $n: the container is that image's" [ "$("$ENGINE" inspect -f '{{.Image}}' "$(id sip)")" = "$("$ENGINE" image inspect -f '{{.Id}}' "$i")" ]
        check "renew $n: registered, with nothing done by hand" back
        check "renew $n: her app is signed in" dev phone up
        rings phone 0001; check "renew $n: a call out" ends phone Active 30
        both_ways "renew $n" phone
        dev phone hangup >/dev/null; over "renew $n, out"
        dev phone forget >/dev/null; company_calls +37251234567; ends phone Incoming 20 >/dev/null || true; dev phone accept >/dev/null
        check "renew $n: a call in" ends phone Active 20
        dev phone hangup >/dev/null; over "renew $n, in"
    done
    check "renew: the settings and the table are as they were" [ "$kept" = "$(cksum "$state/sip/env" "$state/sip/table/people")" ]
    [ $SERVER != ejabberd ] || check "renew: ejabberd went on running" [ "$was" = "$("$ENGINE" inspect -f '{{.Id}} {{.State.StartedAt}}' "$(id $SERVER)")" ]
}
case_switch() {
    local was
    was=$("$ENGINE" inspect -f '{{.Id}} {{.State.StartedAt}}' "$(id $SERVER)")
    rings phone 0001
    check "switch: a call" ends phone Active 20
    menv WITH_SIP=0; up
    check "switch: WITH_SIP=0 in a call: it ends for her" gone phone 20
    over "switch: WITH_SIP=0"
    check "switch: no gateway container" [ -z "$(compose ps -aq sip 2>/dev/null)" ]
    [ $SERVER != ejabberd ] || check "switch: ejabberd went on running" [ "$was" = "$("$ENGINE" inspect -f '{{.Id}} {{.State.StartedAt}}' "$(id $SERVER)")" ]
    check "switch: the table and the settings are there" eval 'grep -q "^alice@" "$state/sip/table/people" && grep -q "^SIP_USER=trunkuser" "$state/sip/env"'
    menv WITH_SIP=1; up
    check "switch: on again: registered" back
    [ $SERVER != ejabberd ] || check "switch: ejabberd still went on running" [ "$was" = "$("$ENGINE" inspect -f '{{.Id}} {{.State.StartedAt}}' "$(id $SERVER)")" ]
    check "switch: her app is signed in" dev phone up
    sleep 2; rings phone 0001
    check "switch: and a call" ends phone Active 30
    both_ways switch phone
    dev phone hangup >/dev/null; over switch
}
by_tls() {     # (red once, never since: so it says what it saw)
    local r rc=0; r=$(ast 'database show registrar' 2>&1) || rc=$?
    grep -qi 'transport=tls' <<<"$r" || { echo "      the operator's registrar, exit code $rc: $r"; return 1; }
}
case_tls() {
    authority "$state/optls" operator DNS:operator
    op sh -c 'printf "%s\n" "[tls]" type=transport protocol=tls bind=0.0.0.0:5061 cert_file=/optls/cert.pem priv_key_file=/optls/key.pem method=tlsv1_2 > /etc/asterisk/tls.conf
        sed -i "s/^media_encryption=no/media_encryption=sdes/; s/^media_encryption_optimistic=yes/media_encryption_optimistic=no/" /etc/asterisk/pjsip.conf'
    "$ENGINE" restart -t 3 "$(id operator)" >/dev/null
    menv SIP_TRANSPORT=tls ENABLE_SIP_SRTP=1; up; sleep 20
    check "tls: a certificate of nobody we know: no registration" eval '! registered'
    check "tls: the log says that it is not registered" wait_for 40 eval 'compose logs sip 2>&1 | grep "Failed Registration" >/dev/null'
    menv SIP_TRANSPORT=tls ENABLE_SIP_SRTP=1 TLS_CA_BUNDLE="$state/optls/ca.pem"; up
    check "tls: with the company's CA in TLS_CA_BUNDLE: registered" back
    menv SIP_TRANSPORT=tls ENABLE_SIP_SRTP=1 TLS_CA_BUNDLE=; cp "$state/optls/ca.pem" "$state/sip/table/ca.pem"
    up
    check "tls: with it in the telephone's own table/ca.pem alone: registered" back
    check "tls: by TLS" by_tls
    rings phone 0001
    check "tls: a call out" ends phone Active 30
    both_ways "tls, SRTP to the company" phone
    dev phone hangup >/dev/null; over tls
    dev phone forget >/dev/null; company_calls +37251234567; ends phone Incoming 15 >/dev/null || true; dev phone accept >/dev/null
    check "tls: a call in" ends phone Active 20
    both_ways "tls, in" phone
    dev phone hangup >/dev/null; over "tls, in"
    op sed -i "s/^media_encryption=sdes/media_encryption=no/; s/^media_encryption_optimistic=no/media_encryption_optimistic=yes/" /etc/asterisk/pjsip.conf
    "$ENGINE" restart -t 3 "$(id operator)" >/dev/null
    menv SIP_TRANSPORT=udp ENABLE_SIP_SRTP=0; up; back
}
hit() {   # the process itself, as a crash does it: the restart policy brings it back
    kill -9 "$("$ENGINE" inspect -f '{{.State.Pid}}' "$(id "$1")")"
}
case_address() {     # as after a power cut: the gateway is there before the company's name is
    well() { "$ENGINE" healthcheck run "$(id sip)" >/dev/null 2>&1; }      # (exit status 1: no; 125: there is no check at all)
    unwell() { local rc=0; well || rc=$?; [ $rc = 1 ]; }
    "$ENGINE" stop -t 3 "$(id operator)" >/dev/null
    "$ENGINE" restart -t 15 "$(id sip)" >/dev/null; sleep 5
    check "address: no name yet: the container is not healthy" unwell
    check "address: the log says what it waits for" eval 'compose logs sip 2>&1 | grep "operator has no address yet" >/dev/null'
    "$ENGINE" start "$(id operator)" >/dev/null
    check "address: the name is there: registered" back
    check "address: and healthy" wait_for 20 well
    dev phone forget >/dev/null; company_calls +37251234567
    check "address: a call in rings" ends phone Incoming 20
    dev phone accept >/dev/null; check "address: she answers" ends phone Active 20
    both_ways address phone
    dev phone hangup >/dev/null; over address
}
case_kills() {
    rings phone 0001; ends phone Active 20 >/dev/null || true; sleep 2
    # (killed and held down for a while: Prosody is back within a second)
    "$ENGINE" kill -s KILL "$(id $SERVER)" >/dev/null; sleep 3
    check "kills: the XMPP server dies in a call: they go on hearing each other" hears phone
    check "kills: and the company hears her" company_hears
    "$ENGINE" start "$(id $SERVER)" >/dev/null
    check "kills: it is back, the gateway connected" eval 'wait_for 120 connected && dev phone up'
    # our app gives a call up when it has to sign in anew, and can tell nobody
    check "kills: her app gives the call up by itself" gone phone 60
    check "kills: and the company is let go within 75 s" wait_for 75 silent
    rings phone 0001
    check "kills: the next call" ends phone Active 30
    sleep 2; ast 'database deltree registrar' >/dev/null; hit sip
    check "kills: the gateway dies in a call: her phone notices" gone phone 60
    check "kills: it is back" back
    ast "channel request hangup all" >/dev/null; sleep 3
    rings phone 0001
    check "kills: the next call" ends phone Active 30
    sleep 2; "$ENGINE" kill -s KILL "$(id operator)" >/dev/null
    check "kills: the company dies in a call: it ends within 90 s" gone phone 90
    "$ENGINE" start "$(id operator)" >/dev/null
    check "kills: registered again" wait_for 90 registered
    rings phone 0001
    check "kills: the next call" ends phone Active 30
    dev phone hangup >/dev/null; over kills
}
# the session timers (RFC 4028, 5 minutes): a call that is confirmed on its way goes on, one whose gateway is dead ends
confirmed() { compose logs operator 2>&1 | grep -ci '^session-expires:\|| *session-expires:'; }
case_long() {
    local n0 n1
    ast 'pjsip set logger on' >/dev/null
    dev phone forget >/dev/null; dev bobs forget >/dev/null
    rings phone 0001; check "long: a call out" ends phone Active 30
    company_calls +37251234568; ends bobs Incoming 15 >/dev/null || true; dev bobs accept >/dev/null
    check "long: a call in beside it" ends bobs Active 20
    sleep 30; n0=$(confirmed)
    sleep 345; n1=$(confirmed)
    check "long: confirmed on the way ($n0 messages with the timer at first, $n1 now)" [ "$n1" -gt "$n0" ]
    check "long: after six minutes: he hears the company" hears bobs
    check "long: the company hears him" company_hears
    dev bobs hangup >/dev/null; sleep 2
    check "long: she hears the company" hears phone
    # her call's recording was given up for his: anew
    ast "channel redirect $(ast 'core show channels concise' | sed -n 's/^\(PJSIP[^!]*\)!.*/\1/p' | sed 1q) sound,s,1" >/dev/null; sleep 5
    check "long: the company hears her" company_hears
    dev phone hangup >/dev/null; over long
    rings phone 0001; ends phone Active 30 >/dev/null || true; sleep 2
    n0=$SECONDS; "$ENGINE" kill -s KILL "$(id sip)" >/dev/null
    check "long: the gateway dies and stays away: the company ends the call within 5 minutes" wait_for 330 silent
    echo "      after $((SECONDS - n0)) s"
    ast 'database deltree registrar' >/dev/null; "$ENGINE" start "$(id sip)" >/dev/null
    check "long: it is back" back
    ast 'pjsip set logger off' >/dev/null
}
set +e    # a step that fails is a red check, not the end
for k in $CASES; do echo "--- $k"; case_$k; done
[ $fail = 0 ] || { echo "--- the gateway's log"; compose logs --tail 40 sip 2>&1 | cut -c1-200; }
exit $fail
