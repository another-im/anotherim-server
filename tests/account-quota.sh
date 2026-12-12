#!/usr/bin/env bash
# The account quota (mod_account_quota) end to end: the image with its own
# configuration and the environment `make env` writes, the quota lowered
# to 4 MiB in the running server (ejabberd.yml's 128 MiB would take minutes
# of traffic to fill), and real stanzas from tests/xmpp-client.py.
#
#   tests/account-quota.sh [IMAGE]    `make test-account-quota`; IMAGE defaults to the Makefile's
#
# Checked: the admin (unshaped) fills its PEP to the byte of the limit, a
# publish past it refused with <resource-constraint/> (type wait), a
# replace with less and a retract making room; bob keeps a vCard and a PEP
# item, then the admin sends him 30 messages of 200000 bytes: his archive
# takes him past the limit, ejabberdctl account_quota_usage says so,
# account_quota_cleanup_account deletes his oldest messages and no more
# than it takes (he is within the limit, the rest of his archive there
# from the first one kept to the last), his vCard and PEP item untouched;
# the admin's own archive (the same 30 messages) goes whole with the
# cleanup the timer runs (cleanup_interval lowered to 3 s), his PEP being
# within 50000 bytes of the limit, and a PEP publish of his that PEP
# alone would take past it is still refused. Exit
# status 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=quota.test
IP=192.0.2.7
NAME=anotherim-server-account-quota-test-$$
state=$root/state/$DOMAIN
LIMIT=4194304

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: containers $NAME $NAME-pg"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
        "$ENGINE" rm -f "$NAME-pg" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

client() {  # client ARGS...: its output in $out, and shown
    out=$(xmpp_client "container:$NAME" "$@" 2>&1 || true)
    echo "$out" | sed 's/^/      /'
}
# part USER PART: the bytes account_quota_usage gives for it
part() {
    ctl account_quota_usage "$1" "$DOMAIN" | awk -v p="$2" '$1 == p { print $2 }'
}
# set_opt OPTION VALUE: mod_account_quota's option in the running server
set_opt() {
    "$ENGINE" exec "$NAME" sh -c "c=/opt/ejabberd/conf/ejabberd.yml
        sed -i '/^  mod_account_quota:\$/,/^  [a-z]/{/^    $1: /d}' \$c
        sed -i 's/^  mod_account_quota:\$/&\n    $1: $2/' \$c
        grep -qx '    $1: $2' \$c && ejabberdctl reload_config" >/dev/null
}

make_env
certs
start_server
check "ejabberd.yml's limit is 128 MiB" [ "$("$ENGINE" exec "$NAME" sed -n '/^  mod_account_quota:$/,/^  [a-z]/p' \
    /opt/ejabberd/conf/ejabberd.yml | grep -c '^    limit: 134217728$')" = 1 ]
set_opt limit $LIMIT
# the admin, whose connection no shaper slows (c2s_shaper: everyone
# else's 3000 bytes a second would take minutes for a few MiB)
ctl register admin "$DOMAIN" secret-admin >/dev/null
ctl register bob "$DOMAIN" secret-bob >/dev/null
check "account_quota_usage of a new account: nothing, and the limit" \
    [ "$(part bob total)/$(part bob limit)" = "0/$LIMIT" ]

client pepquota localhost 5223 "admin@$DOMAIN" secret-admin $LIMIT
check "PEP: 20 items of 200000 bytes taken, the 21st refused: resource-constraint, wait" \
    has "accepted: 20 of 200000 bytes" "the next: error resource-constraint wait"
check "PEP: an item to the very byte of the limit taken, one more refused" \
    has "filled to the limit: result" "one item more: error resource-constraint wait"
check "PEP: the items there read back" has "item i0 readable: yes" "item i19 readable: yes"
check "PEP: a replace one byte larger refused; smaller, and back to the limit, taken" \
    has "a replace with one byte more: error resource-constraint wait" "a replace with less: result" "back to the limit: result"
check "PEP: a retract makes room for one item, no more" \
    has "retract: result" "a new item in its room: result" "and one more: error resource-constraint wait"

client keep localhost 5223 "bob@$DOMAIN" secret-bob
check "bob keeps a vCard and a PEP item" has "vcard: result" "pep: result"
pep=$(part bob pep) vcard=$(part bob vcard)
client mamfill localhost 5223 "admin@$DOMAIN" secret-admin "bob@$DOMAIN" 30 200000
sleep 2
mam=$(part bob mam) total=$(part bob total)
echo "      bob: pep $pep vcard $vcard mam $mam total $total"
check "bob's archive takes him past the limit" [ "$mam" -gt 6000000 -a "$total" -gt $LIMIT ]

out=$(ctl account_quota_cleanup_account bob "$DOMAIN")
echo "$out" | sed 's/^/      /'
deleted=$(sed -n "s/^bob@$DOMAIN: \([0-9]*\) archived messages .*/\1/p" <<<"$out")
check "account_quota_cleanup_account deletes some of bob's archive" [ "${deleted:-0}" -gt 0 ]
total2=$(part bob total) mam2=$(part bob mam)
echo "      bob after: mam $mam2 total $total2"
check "bob is within the limit, by less than one message" [ "$total2" -le $LIMIT -a $((total2 + 210000)) -gt $LIMIT ]
check "bob's vCard and PEP bytes untouched" [ "$(part bob pep)/$(part bob vcard)" = "$pep/$vcard" ]
client held localhost 5223 "bob@$DOMAIN" secret-bob
check "bob's oldest messages gone, the rest there to the last" has "mam: $((30 - deleted)) first m$deleted last m29"
check "bob's vCard photo and PEP item read back" has "vcard photo: 20000" "pep k1: yes"

admin_mam=$(part admin mam) admin_pep=$(part admin pep)
check "the admin's archive is there (the timer runs hourly)" [ "${admin_mam:-0}" -gt 6000000 ]
set_opt cleanup_interval 3
check "the timer's cleanup empties the admin's archive, his PEP near the limit" \
    wait_for 30 sh -c "[ \"\$($ENGINE exec $NAME ejabberdctl account_quota_usage admin $DOMAIN | awk '\$1 == \"mam\" { print \$2 }')\" = 0 ]"
check "his PEP untouched" [ "$(part admin pep)" = "$admin_pep" ]
client publish1 localhost 5223 "admin@$DOMAIN" secret-admin urn:test:more $((LIMIT - admin_pep + 100))
check "the admin's archive empty: a publish past the limit by PEP alone refused" has "publish: error resource-constraint wait"
out=$(ctl account_quota_cleanup)
check "account_quota_cleanup: nothing more to do" has "0 accounts trimmed: 0 archived messages (0 bytes) deleted"
check "no module error in the log" sh -c "! $ENGINE logs $NAME 2>&1 | grep -E '\\[(error|critical)\\].*mod_account_quota'"

exit $fail
