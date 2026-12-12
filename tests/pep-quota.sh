#!/usr/bin/env bash
# The PEP quota (mod_pep_quota) end to end: the image with its own
# configuration and the environment `make env` writes, and real stanzas
# from tests/xmpp-client.py.
#
#   tests/pep-quota.sh [IMAGE]    `make test-pep-quota`; IMAGE defaults to the Makefile's
#
# Checked: the admin (unshaped) fills its PEP with items of 200000 bytes, 52 taken and the
# 53rd refused with <resource-constraint/> (type wait); an item filling it
# to the very byte (10 MiB, ejabberd.yml's limit) is taken, one more
# refused; the items there are read back; a replace one byte larger is
# refused, one smaller and one back to the limit taken; a retract makes
# room for one item and no more; a node of one item takes a new id in the
# old one's place, but not a bigger one past the limit. Exit status 0 when
# every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
IMAGE=${1:-${IMAGE:-localhost/anotherim-server:ejabberd}}
DOMAIN=quota.test
IP=192.0.2.7
NAME=anotherim-server-pep-quota-test-$$
state=$root/state/$DOMAIN

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup

client() {  # client ARGS...: its output in $out, and shown
    out=$(xmpp_client "container:$NAME" "$@" 2>&1 || true)
    echo "$out" | sed 's/^/      /'
}

make_env
certs
start_server
# the admin, whose connection no shaper slows (c2s_shaper: everyone
# else's 3000 bytes a second would take an hour to fill 10 MiB)
ctl register admin "$DOMAIN" secret-admin >/dev/null

client pepquota localhost 5223 "admin@$DOMAIN" secret-admin
check "52 items of 200000 bytes taken, the 53rd refused: resource-constraint, wait" \
    has "accepted: 52 of 200000 bytes" "the next: error resource-constraint wait"
check "an item to the very byte of 10 MiB taken, one more refused" \
    has "filled to the limit: result" "one item more: error resource-constraint wait"
check "the items there read back" has "item i0 readable: yes" "item i51 readable: yes"
check "a replace one byte larger refused; smaller, and back to the limit, taken" \
    has "a replace with one byte more: error resource-constraint wait" "a replace with less: result" "back to the limit: result"
check "a retract makes room for one item, no more" \
    has "retract: result" "a new item in its room: result" "and one more: error resource-constraint wait"
check "a node of one item: a new id in the old one's place, a bigger one refused" \
    has "one-item node, first: result" "one-item node, a new id in its place: result" \
        "one-item node, a bigger one: error resource-constraint wait"
check "no module error in the log" sh -c "! $ENGINE logs $NAME 2>&1 | grep -E '\\[(error|critical)\\].*mod_pep_quota'"

exit $fail
