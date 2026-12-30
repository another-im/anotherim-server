# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# tests/sip/calls.sh: calls and what is heard in them, for tests/sip.sh and
# tests/sip-cluster.sh: the devices (device.tcl) in the container `device`, the
# telephone company's Asterisk in `operator`. Sourced after lib.sh; the script
# has set DOMAIN and has `id SERVICE`, the container of it.

number() { echo "+372555$1@sip.$DOMAIN"; }
rings() {   # rings NAME NUMBER: NAME calls it; what was heard before is gone
    op rm -f /tmp/heard.wav /tmp/both.wav; dev "$1" forget >/dev/null; dev "$1" call "$(number "$2")" >/dev/null
}
dev() { "$ENGINE" exec "$(id device)" tclsh9.0 /rig/device.tcl "$@" 2>&1; }          # dev NAME VERB ARG...
serve() {   # serve NAME USER [HOST]: the device NAME of USER, signed in (at that server)
    local d; d=$(id device)
    "$ENGINE" exec "$d" rm -f "/tmp/$1.port"
    "$ENGINE" exec -d ${3:+-e "SERVER=$3"} "$d" sh -c "exec tclsh9.0 /rig/device.tcl serve $1 $2@$DOMAIN secret-$2 >/tmp/$1.log 2>&1" >/dev/null
    wait_for 20 "$ENGINE" exec "$d" test -e "/tmp/$1.port" && dev "$1" up >/dev/null
}
op() { "$ENGINE" exec "$(id operator)" "$@"; }
ast() { op asterisk -rx "$1"; }
registered() { ast 'pjsip show contacts' | grep 'trunkuser/sip:' >/dev/null; }
company_calls() {   # company_calls NUMBER [CALLER]: answered, the company plays its tone
    op sh -c "rm -f /tmp/results /tmp/heard.wav /tmp/both.wav; printf '%s\n' 'Channel: Local/$1@customer/n' 'Setvar: CALLER=${2-+3725559999}' 'Context: sound' 'Extension: s' 'WaitTime: 120' > /tmp/call; mv /tmp/call /var/spool/asterisk/outgoing/"
}
result() { op cat /tmp/results 2>/dev/null | grep " $1\$" >/dev/null; }      # result "BUSY 17": the company's word for the end
silent() { [ "$(ast 'core show channels count' | sed -n 's/^\([0-9]*\) active channels*/\1/p')" = 0 ]; }

company_hears() {   # the last 3 s it recorded are the client's 440 Hz
    local h; h=$(op python3 /tone.py /tmp/heard.wav 3) || h="no recording"
    echo "      the company hears: $h"
    awk '{exit !($1 > 0.02 && $2 == 440 && $3 > 0.7)}' <<<"$h"
}
company_hears_nothing() { local h; h=$(op python3 /tone.py /tmp/heard.wav 1.5); echo "      the company hears: $h"; awk '{exit !($1 < 0.005)}' <<<"$h"; }
hears() {   # hears NAME: some 50 packets a second, with a level
    local h; h=$(dev "$1" hear 2) || return 1; h=${h##*$'\n'}
    echo "      $1 hears: $h (packets in 2 s, level)"
    awk '{exit !($1 > 60 && $2 > 0.02)}' <<<"$h"
}
hears_nothing() { local h; h=$(dev "$1" hear 2) || return 1; h=${h##*$'\n'}; echo "      $1 hears: $h"; awk '{exit !($2 < 0.005)}' <<<"$h"; }
both_ways() {   # both_ways WHAT NAME: sound each way, and the client's level is the company's tone
    sleep 4
    check "$1: the company hears $2's tone" company_hears
    check "$1: $2 hears the company" hears "$2"
}
ends() { dev "$1" wait "$2" "${3:-15}"; }            # ends NAME Ended|Failed|Missed [SECONDS]: prints what the client says of it
gone() { dev "$1" gone "${2:-15}"; }                 # gone NAME [SECONDS]: the last call is over, one way or another; prints how
over() { check "$1: over at the company too" wait_for 10 silent; }

authority() {   # authority DIR NAME SAN: a CA of the rig's own, and a certificate of NAME under it
    mkdir -p "$1"; (cd "$1" && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj "/CN=Rig CA of $2" -keyout ca.key -out ca.pem &&
        openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$2" -addext "subjectAltName=$3" -addext basicConstraints=CA:FALSE -keyout key.pem -out csr.pem &&
        openssl x509 -req -in csr.pem -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -copy_extensions copy -out cert.pem) >/dev/null 2>&1
    chmod 0644 "$1"/*
}
