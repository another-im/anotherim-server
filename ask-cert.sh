#!/bin/sh
# make up's last step with CERTS=acme on ejabberd: a Let's Encrypt certificate for the names given, when it holds none
# for one of them. ejabberd takes an order only for names it serves, and a part's name (mux.<domain>, or
# conference.<domain> with ROOMS=mux) is one only once the part has connected; an order with any other fails whole. So a
# name it does not serve yet is left out of the first order, the domain has its certificate at once, and all of them are
# asked for again until the part is there, for a minute (ASK_FOR, seconds).
#
#   ask-cert.sh NAME...     COMPOSE is the compose command with its --env-file
set -eu
ctl() { $COMPOSE exec -T ejabberd ejabberdctl "$@" </dev/null; }
list() { echo "$*" | sed 's/ \([^ ]*\)$/ and \1/; s/ \([^ ]*\) and/, \1 and/'; }
order() { out=$(ctl request_certificate "$(echo "$*" | tr ' ' ,)" 2>&1); }
# the name ejabberd says it does not serve
unknown() { printf '%s\n' "$out" | sed -n 's/.*unacceptable virtual host: *\([^ "]*\).*/\1/p' | head -n 1; }
fail() { printf '%s\n' "$out" >&2; exit 1; }

ctl started
held=$(ctl list_certificates)
missing=
for n; do printf '%s\n' "$held" | grep -q "^$n[[:space:]]" || missing="$missing $n"; done
[ -n "$missing" ] || exit 0
echo "make up: asking Let's Encrypt for $(list "$@")"

now=$* later=
while [ -n "$now" ] && ! order $now; do
    bad=$(unknown)
    [ -n "$bad" ] || fail
    case " $now " in *" $bad "*) ;; *) fail ;; esac
    later="$later $bad"
    left= lacks=
    for n in $now; do
        [ "$n" != "$bad" ] || continue
        left="$left $n"
        case "$missing " in *" $n "*) lacks=1 ;; esac
    done
    now=${left# }
    [ -n "$lacks" ] || now=     # what is left has its certificate
done
[ -n "$later" ] || exit 0
end=$(($(date +%s) + ${ASK_FOR:-60}))
until order "$@"; do
    [ -n "$(unknown)" ] || fail
    if [ "$(date +%s)" -ge "$end" ]; then
        echo "make up: no certificate for$later yet: the part of that name has not connected to ejabberd (make status, make logs). Everything else is up; make up again asks again" >&2
        exit 1
    fi
    sleep 3
done
