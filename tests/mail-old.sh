#!/usr/bin/env bash
# From deltagram 0.0.6 to this tree's mail side, live, on ejabberd:
# `make test-mail-old`. OLD_REF is a tree that runs the older line (the
# release 202612.1, whose tag is gone: its commit), OLD_DELTAGRAM_IMAGE its gateway, OLD_IMAGE its server;
# IMAGE, APUSHD_IMAGE, DELTAGRAM_IMAGE and MAILHOST_IMAGE this tree's. The
# network is closed, and the old gateway's smarthost an address nobody has:
# what it is to send waits in its queue.
#
# Checked: make env finds the real queue of the old store, says how many mails
# wait, writes nothing, and the old gateway goes on; with DROP_OLD_QUEUE=1 it
# takes the deployment over and says what changes, and make up drops them,
# each logged; the new gateway has the old one's user and its keys; the
# mailbox takes the XMPP password.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
D=${DOMAIN:-mail-old.test} IP=127.0.0.1
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-anotherim-mail-old}
OLD_REF=${OLD_REF:-e51ab2411681}
: "${IMAGE:?}" "${APUSHD_IMAGE:?}" "${DELTAGRAM_IMAGE:?}" "${MAILHOST_IMAGE:?}" "${OLD_IMAGE:?}" "${OLD_DELTAGRAM_IMAGE:?}"
# compose takes these from the environment before compose.env: other names here, and none left exported
new=$IMAGE apushd=$APUSHD_IMAGE gateway=$DELTAGRAM_IMAGE mailhost=$MAILHOST_IMAGE
unset IMAGE APUSHD_IMAGE DELTAGRAM_IMAGE MAILHOST_IMAGE
work=$(mktemp -d "${RIG_TMP:-${TMPDIR:-/tmp}}/mail-old.XXXXXX")
mkdir "$work/old" && git -C "${REPO:-$root}" archive "$OLD_REF" | tar -xf - -C "$work/old"
state=$root/state/$D
compose() { (cd "$tree" && $COMPOSE --env-file "state/$D/compose.env" "$@"); }
wipe() { [ ! -d "$1" ] || rm -rf -- "$1" 2>/dev/null || "$ENGINE" unshare rm -rf -- "$1"; }
cleanup() {
    [ "${KEEP:-0}" != 1 ] || { echo "kept: $state, $work"; return; }
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe "$state"; wipe "$work"
}
project_free
[ ! -e "$state" ] || { echo "$state is there: another run's"; exit 2; }
on_exit cleanup
printf 'services:\n  ejabberd: {ports: !reset []}\nnetworks:\n  default: {internal: true}\n' > "$work/rig.yaml"
printf 'services:\n  mailhost: {ports: !reset [], volumes: ["%s/ca.pem:/etc/rig-ca.pem:ro"]}\nnetworks:\n  mail: {internal: true}\n' "$work" > "$work/rig-mail.yaml"
files() { export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$tree/state/$D/compose.env"):$work/rig.yaml$1; }
mk() { make -C "$tree" --no-print-directory -s "$@" DOMAIN=$D 2>&1; }
ready() { compose exec -T ejabberd ejabberdctl status 2>/dev/null | grep -q 'is running in that node'; }
client() { xmpp_client "container:$(compose ps -q ejabberd)" "$@"; }
gwlog() { compose logs --no-color deltagram 2>/dev/null; }

# --- the old deployment, a mail in its queue
tree=$work/old
# (its own names for the settings, older than this tree's)
old=(IP=$IP IMAGE="$OLD_IMAGE" APUSHD_IMAGE="$apushd" DELTAGRAM=1 DELTAGRAM_IMAGE="$OLD_DELTAGRAM_IMAGE" SMARTHOST=192.0.1.1:25 POW_DIFFICULTY=1 REGISTRATION_TIMEOUT=infinity)
mk env "${old[@]}" >/dev/null; mk certs-selfsigned >/dev/null; files ""
mk up >/dev/null || true
check "the older line runs ($OLD_REF, $OLD_DELTAGRAM_IMAGE)" wait_for 180 ready
compose exec -T ejabberd ejabberdctl register ann $D secret-ann >/dev/null
check "its gateway is connected" wait_for 90 eval 'gwlog | grep "connected as delta.$D" >/dev/null'
for n in 1 2 3; do client send localhost 5223 ann@$D secret-ann "carl\\40far.example@delta.$D" "waits $n" >/dev/null 2>&1 || true; done
sleep 5
gwlog | grep -v debug | tail -4 | cut -c1-260 | sed 's/^/      /'
key=$("$ENGINE" unshare cat "$tree/state/$D/deltagram/key" 2>/dev/null || cat "$tree/state/$D/deltagram/key")

# --- this tree takes it over
mkdir -p "$root/state"
"$ENGINE" unshare cp -a "$tree/state/$D" "$root/state/" 2>/dev/null || cp -a "$tree/state/$D" "$root/state/"
tree=$root
take() { mk env IP=$IP IMAGE="$new" MAILHOST_IMAGE="$mailhost" MAIL_ADMIN=ann MAIL_FOR_EVERYBODY=1 DELTAGRAM_IMAGE="$gateway" "$@"; }
runs() { "$ENGINE" ps --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" --format "{{.Image}}" | grep -F "$OLD_DELTAGRAM_IMAGE" >/dev/null; }
was=$(cksum < "$state/compose.env")
rc=0; out=$(take) || rc=$?
{ grep 'make env:.*queue' <<<"$out" || tail -5 <<<"$out"; } | sed 's/^/      /'
check "make env counts what waits in the old store, and writes nothing" \
    eval '[ $rc != 0 ] && grep -qE "make env: [1-9][0-9]* mails of 1 accounts still wait" <<<"$out" && [ "$(cksum < "$state/compose.env")" = "$was" ] && [ ! -e "$state/mailhost" ]'
check "the old gateway runs on" runs
rc=0; out=$(take DROP_OLD_QUEUE=1) || rc=$?
{ grep 'mail:' <<<"$out" || tail -5 <<<"$out"; } | cut -c1-500 | sed 's/^/      /'
check "with DROP_OLD_QUEUE=1 it says what ran, what is taken over and what the names belong to" \
    eval '[ $rc = 0 ] && grep -q "this deployment ran $OLD_DELTAGRAM_IMAGE" <<<"$out" && grep -q "are taken over" <<<"$out" && grep -q "The MX record, the certificate and the PTR" <<<"$out"'
check "the old gateway still runs, until make up" runs
cat "$state/certs/server.pem" > "$work/ca.pem"; echo "XMPP_CA=/etc/rig-ca.pem" >> "$state/mailhost/env"
files ":$work/rig-mail.yaml"
rc=0; out=$(mk up) || rc=$?
{ grep 'old queue' <<<"$out" || tail -5 <<<"$out"; } | cut -c1-200 | sed 's/^/      /'
check "make up drops them, each is logged, and the mail side comes up" eval '[ $rc = 0 ] && [ "$(grep -c "old queue dropped" <<<"$out")" = 3 ]'
up() { "$ENGINE" exec "$(compose ps -q mailhost)" /usr/local/bin/health >/dev/null 2>&1 && "$ENGINE" exec "$(compose ps -q deltagram)" /usr/local/bin/deltagram-health >/dev/null 2>&1; }
check "the mail server and the new gateway are healthy" wait_for 240 up
check "the new gateway knows the old one's user" wait_for 60 eval 'gwlog | grep "1 users known to the engine" >/dev/null'
check "under the same master key" [ "$("$ENGINE" unshare cat "$state/deltagram/key" 2>/dev/null || cat "$state/deltagram/key")" = "$key" ]
out=$("$ENGINE" run --rm --network "container:$(compose ps -q mailhost)" "$PYTHON_IMAGE" python3 -c "
import imaplib, ssl
c = ssl.create_default_context(); c.check_hostname = False; c.verify_mode = ssl.CERT_NONE
print(imaplib.IMAP4_SSL('127.0.0.1', 993, ssl_context=c).login('ann@$D', 'secret-ann')[0])" 2>&1 || true)
check "her mailbox takes the XMPP password" grep -qx OK <<<"$out"
[ $fail = 0 ] && echo "all checks pass" || { echo "some checks FAILED"; compose logs --no-color deltagram mailhost 2>&1 | tail -30; }
exit $fail
