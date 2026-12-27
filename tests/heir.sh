#!/usr/bin/env bash
# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# An account is deleted, the operator gives its name to somebody else: what
# of the old one's does the new person find, and what goes on for the old one?
#
#   tests/heir.sh [ejabberd|prosody|openfire]     `make test-heir [SERVER=prosody]`
#
# IMAGE and APUSHD_IMAGE are the images. zoe has a contact, an archive, a
# message that waits, PEP (bookmarks, OMEMO's list of devices, an avatar),
# a vCard, private storage, a block list, a room of her own, a place in
# somebody's room for members, which she follows, a phone with push, a
# device's token and a file (tests/heir/client.py seed). She deletes the
# account in her client while another device is on, yan is deleted by the
# operator. The name is refused to who registers in a client, freed, and
# taken by somebody else, who finds none of it; her contact keeps his copy of
# their talk and can add the new one; what is written to the new one rings no
# phone of the old one's. KEEP=1 leaves the project.
#
# With OLD_IMAGE, an image of Prosody from before 2026.12-3 kept a deleted name
# shut, this instead: the name is given away there, the deployment goes on to
# IMAGE, and the one who has it changes the password (docs/accounts.md): from
# then on no notification goes to a device but theirs.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-${SERVER:-ejabberd}}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
case $SERVER in ejabberd | prosody | openfire) ;; *) echo "tests/heir.sh: ejabberd, prosody or openfire, not $SERVER"; exit 2 ;; esac
IMAGE=${IMAGE:?IMAGE=<the $SERVER image>}
APUSHD_IMAGE=${APUSHD_IMAGE:-dev.another.im/another-im/apushd:0.6-rc3}
project anotherim-heir-$SERVER
project_free
DOMAIN=heir-$SERVER.test
state=$root/state/$DOMAIN
cd "$root"
mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
wipe() { [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: COMPOSE_PROJECT_NAME=$COMPOSE_PROJECT_NAME COMPOSE_FILE=$COMPOSE_FILE $COMPOSE --env-file $state/compose.env down -v"; return; fi
    [ ! -f "$state/rig.yaml" ] || compose down -v >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup
wipe
# (exported: compose takes IMAGE from the environment before compose.env)
new_image=$IMAGE; export IMAGE=${OLD_IMAGE:-$IMAGE}
# (the Telegram gateway, which never reaches Telegram here: with it on a name is freed by free-name.sh alone)
telegram=(); [ -n "${OLD_IMAGE:-}" ] || telegram=(WITH_TACKYGRAM=yes TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x TACKYGRAM_IMAGE="${TACKYGRAM_IMAGE:-dev.another.im/another-im/tackygram:0.7-rc3}")
mk env IP=192.0.2.93 SERVER=$SERVER WEB_ENABLED=no REGISTRATION_INTERVAL=infinity IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "${telegram[@]}" >/dev/null 2>&1
{ echo "services:"
  echo "  $SERVER: {ports: !reset [], cpus: 1.2, mem_limit: 1500m, logging: {driver: $RIG_LOG}, networks: {default: {aliases: [$DOMAIN]}}}"
  [ "$SERVER" = ejabberd ] || echo "  turn: {ports: !reset []}"
  [ ${#telegram[@]} = 0 ] || echo "  tackygram: {ports: !reset [], cpus: 0.5}"
  echo "  apushd: {environment: {APUSHD_LOG: debug}}"      # says what its demo module is given
  echo "  postgres: {cpus: 0.4, command: [postgres, -c, fsync=off, -c, synchronous_commit=off]}"
  echo "networks:"
  echo "  default: {internal: true}"; } > "$state/rig.yaml"
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$state/rig.yaml
mk certs-selfsigned >/dev/null
python3 - "$state/apushd/settings.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
s["pushModules"]["demo"] = {"type": "demo"}
json.dump(s, open(sys.argv[1], "w"), indent=2)
PY
up() { grep -qi 'is running' <<<"$(mk status 2>&1)"; }
# (the released image, which make up refuses with this tree's settings, by compose itself: its names are asked, not its settings)
start() { if [ -n "${OLD_IMAGE:-}" ]; then compose up -d; else mk up; fi; }
start >"$state/up.log" 2>&1 || { tail -20 "$state/up.log"; exit 1; }
wait_for 240 up || { compose logs --tail 40 $SERVER; exit 1; }

# --- the servers' own ways
case $SERVER in
    ejabberd)
        ctl() { compose exec -T ejabberd ejabberdctl "$@" 2>&1; }
        make_() { ctl register "$1" $DOMAIN "$2"; }; del() { ctl unregister "$1" $DOMAIN; }; service=upload.$DOMAIN ;;
    prosody)
        ctl() { compose exec -T prosody prosodyctl "$@" 2>&1; }
        make_() { ctl register "$1" $DOMAIN "$2"; }; del() { ctl shell user delete "$1@$DOMAIN"; }
        service=upload.$DOMAIN ;;
    openfire)
        ctl() { compose exec -T openfire openfirectl "$@" 2>&1; }
        make_() { ctl register "$1" "$2"; }; del() { ctl unregister "$1"; }; service=httpfileupload.$DOMAIN ;;
esac
demo="pushModule=demo apushEncryptionPublicKey=$(head -c 32 /dev/urandom | base64)"     # (as an app registers; Openfire takes no other)
left=()    # (a gateway before 0.7-rc3 cannot end a link)
free() { ENGINE=$ENGINE COMPOSE="$COMPOSE" scripts/free-name.sh $DOMAIN "$1" --yes "${left[@]}" 2>&1; }
in_net() { "$ENGINE" run --rm -i --cpus 0.5 --network "container:$(compose ps -q $SERVER)" -v "$here:/t:ro,z" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 "$@" 2>&1 || true; }
h() { local w=$1; shift; in_net /t/heir/client.py "$w" localhost $DOMAIN "$@"; }
c() { local w=$1; shift; in_net /c.py "$w" localhost 5223 "$@"; }
show() { sed 's/^/      /' <<<"$out" | cut -c1-300; }
is() { grep -qxF -- "$1" <<<"$out"; }
rung() { { compose logs --no-log-prefix apushd 2>&1 || true; } | grep 'msg="demo push envelope"' | grep -cF "token=#$(printf %s "$1" | sha256sum | cut -c1-8) " || true; }
names() { compose exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" --data-only "$POSTGRES_DB"' 2>/dev/null |
    awk -v n="$1" '/^COPY /{t = $2} /^\\\.$/{t = ""} t && index($0, n) {k[t]++} END {for (t in k) printf "%s:%d ", t, k[t]}'; }

wait_for 60 eval 'compose logs --no-log-prefix apushd 2>&1 | grep "msg=connected" >/dev/null' || true
check "apushd is connected" eval 'compose logs --no-log-prefix apushd 2>&1 | grep "msg=connected" >/dev/null'
[ "$fail" = 0 ] || { compose ps -a; compose logs --no-log-prefix apushd 2>&1 | tail -15 | cut -c1-300; }
for u in bob zoe yan; do make_ $u old-$u >/dev/null; done
if [ -n "${OLD_IMAGE:-}" ]; then
    says() { c send bob@$DOMAIN old-bob zoe@$DOMAIN "$1" >/dev/null; sleep "${2:-8}"; }
    out=$(h seed zoe old-zoe bob old-bob -)
    wait_for 40 eval '[ "$(rung old-zoe)" -ge 1 ]' || true; sleep 25; n=$(rung old-zoe)     # (apushd wakes one phone once in 15 s)
    del zoe >/dev/null; make_ zoe new-zoe >/dev/null || true
    c fenable zoe@$DOMAIN new-zoe push.$DOMAIN new-phone offline $demo >/dev/null; says one
    check "on the older image: the name is given away, and a device from before is in its record ($n, then $(rung old-zoe); $(rung new-phone))" \
        eval '[ "$n" -ge 1 ] && [ "$(rung old-zoe)" -gt "$n" ] && [ "$(rung new-phone)" -ge 1 ]'
    IMAGE=$new_image; mk env IP=192.0.2.93 SERVER=$SERVER IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" >/dev/null 2>&1; mk up >/dev/null 2>&1 || true
    check "the deployment goes on to the new image" wait_for 240 eval 'up && grep -q "^sasl" <<<"$(c offer $DOMAIN)"'
    sleep 25; n=$(rung old-zoe); says "on the new image"
    check "where the device from before is still notified ($n, then $(rung old-zoe))" eval '[ "$(rung old-zoe)" -gt "$n" ]'
    sleep 25; c raw zoe@$DOMAIN new-zoe "<iq type='set' id='pw' to='$DOMAIN'><query xmlns='jabber:iq:register'><username>zoe</username><password>third-zoe</password></query></iq>" >/dev/null
    check "she changes the password" eval 'grep -q "^sasl2 SCRAM-SHA-256: accepted" <<<"$(c mechs zoe@$DOMAIN third-zoe SCRAM-SHA-256)"'
    c fenable zoe@$DOMAIN third-zoe push.$DOMAIN new-phone offline $demo >/dev/null
    n=$(rung old-zoe) m=$(rung new-phone); says two
    check "her own device is notified ($m, then $(rung new-phone)), no other ($n, then $(rung old-zoe))" eval '[ "$(rung new-phone)" -gt "$m" ] && [ "$(rung old-zoe)" = "$n" ]'
    compose restart $SERVER >/dev/null 2>&1; wait_for 240 up || true; sleep 25; says three
    check "nor after a restart ($(rung old-zoe))" [ "$(rung old-zoe)" = "$n" ]
    exit $fail
fi
for u in zoe yan; do
    out=$(h seed $u old-$u bob old-bob -); [ $u = yan ] && is "contacts before: both" && is "push: result" && is "follows the club: result" || show
    check "$u has a contact, a phone with push, a room, a place in bob's, and follows it" eval 'is "contacts before: both" && is "push: result" && is "member of the club: result" && is "follows the club: result"'
done
tok=$(c token zoe@$DOMAIN old-zoe phone | sed -n 's/^token //p')
in_net /t/uploads-s3.py put $service zoe@$DOMAIN old-zoe localhost:5223 http://localhost:5445 zoe.bin:200000:a/b > "$state/sent" || true
[ $SERVER = ejabberd ] || in_net /t/uploads-s3.py put $service yan@$DOMAIN old-yan localhost:5223 http://localhost:5445 yan.bin:70000:a/b > "$state/sent-yan" || true
quota() { ENGINE=$ENGINE COMPOSE="$COMPOSE" scripts/quota.sh $DOMAIN "$@" 2>&1 || true; }
all_of() { quota files "$1" | grep -o '"older_than_days":0,"files":[0-9]*,"bytes":[0-9]*' || true; }
check "her file is there" eval 'grep -q " 200 " <<<"$(in_net /t/uploads-s3.py get http://localhost:5445 < "$state/sent")"'
wait_for 40 eval '[ "$(rung old-zoe)" -ge 1 ] && [ "$(rung old-yan)" -ge 1 ]' || true; sleep 5
before=$(rung old-zoe) yan=$(rung old-yan); check "both phones are rung for what is said to them ($before, $yan)" [ "$before" -ge 1 -a "$yan" -ge 1 ]; echo "      her phone rang $before times; in the database: $(names zoe)"

out=$(h gone zoe old-zoe); show
check "she deletes the account in a client: her other device is out" is "the other device: is out"
# yan went before the server did all this (on Prosody: with the rooms' module away)
[ $SERVER != prosody ] || ctl shell module unload muc_account_gone conference.$DOMAIN >/dev/null || echo "      (this image has no such module)"
out=$(del yan) || show; sleep 2
[ $SERVER != prosody ] || ctl shell module load muc_account_gone conference.$DOMAIN >/dev/null || true
sleep 5
out=$(h asks bob old-bob yan); is "asked to see her: sent" || { show; fail=1; }
out=$(h asks bob old-bob zoe); show
check "her contact, who sees her no more, asks to see her again" eval '! grep -E "^she is in his list:.*\((to|from|both)\)" <<<"$out" >/dev/null && is "asked to see her: sent"'
check "her contact is given no keys of hers any more, and keeps his copy of their talk" \
    eval '! grep -q "^her keys: \[.old.\]" <<<"$out" && grep -q "^his copy of their talk: .*old secret for zoe" <<<"$out"'
echo "      in the database: $(names zoe)"
# the files of a name that is shut are the operator's to see and to delete, by the name (ejabberd's went with the account)
if [ $SERVER = ejabberd ]; then check "her file went with her, for everybody" eval '[ -s "$state/sent" ] && ! grep -q " 200 " <<<"$(in_net /t/uploads-s3.py get http://localhost:5445 < "$state/sent")"'
else
    check "her files are counted by her name ($(all_of zoe))" [ "$(all_of zoe)" = '"older_than_days":0,"files":1,"bytes":200000' ]
    out=$(quota files yan 0 --delete); show; check "yan's are deleted by it, today's too" grep -q '"files":1,"bytes":70000,"deleted":true' <<<"$out"
    check "... for everybody" eval '[ -s "$state/sent-yan" ] && ! grep -q " 200 " <<<"$(in_net /t/uploads-s3.py get http://localhost:5445 < "$state/sent-yan")"'
fi
out=$(c invitereg $DOMAIN zoe new-zoe -); check "the name is refused in a client" eval '! grep -q "register zoe: result" <<<"$out"'
if [ $SERVER = prosody ]; then
    t=$({ ctl shell invite create_account $DOMAIN || true; } | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
    out=$(c invitereg $DOMAIN zoe new-zoe "$t"); check "with an invitation too" eval '[ -n "$t" ] && ! grep -q "register zoe: result" <<<"$out"'
    out=$(ctl shell user create zoe@$DOMAIN new-zoe || true); show; check "and by prosodyctl shell, which says how to free it" grep -q "tombstones free zoe@$DOMAIN" <<<"$out"
    out=$(printf 'new-zoe\nnew-zoe\n' | compose exec -T prosody prosodyctl adduser zoe@$DOMAIN 2>&1 || true); check "by adduser" grep -q "tombstones free zoe@$DOMAIN" <<<"$out"
fi
out=$(make_ zoe new-zoe || true); check "by the operator's command ($(tail -1 <<<"$out" | cut -c1-120))" eval '! grep -q accepted <<<"$(c mechs zoe@$DOMAIN new-zoe SCRAM-SHA-256)"'
case $SERVER in
    ejabberd) out=$(ctl remove_tombstone zoe $DOMAIN || true) ;;
    prosody) out=$(ctl shell tombstones free zoe@$DOMAIN || true) ;;
    openfire) out=$(ctl free zoe || true) ;;
esac
show; check "Telegram on: the server's own command does not free it, and names the one that does" grep -q "free-name.sh .* zoe" <<<"$out"
make_ zoe new-zoe >/dev/null || true; check "it is still shut" eval '! grep -q accepted <<<"$(c mechs zoe@$DOMAIN new-zoe SCRAM-SHA-256)"'
if ! compose exec -T tackygram tackygram forget -h >/dev/null 2>&1; then
    out=$(free zoe || true); show; check "nor does free-name.sh with a gateway that cannot end the link: it names the image to change" grep -q "TACKYGRAM_IMAGE=.*" <<<"$out"
    left=(--leave tackygram)
fi
out=$(free bob || true); check "a name that has an account is not freed ($(tail -1 <<<"$out" | cut -c1-100))" eval 'grep -q accepted <<<"$(c mechs bob@$DOMAIN old-bob SCRAM-SHA-256)"'

for u in zoe yan; do
    out=$(free $u || true); echo "      freed: $(tail -1 <<<"$out" | cut -c1-200)"
    [ $u = yan ] || [ $SERVER = ejabberd ] || check "how many files stay is said, and the command that deletes them" grep -q "1 files that zoe@$DOMAIN sent stay.*quota.sh $DOMAIN files zoe@$DOMAIN 0 --delete" <<<"$out"
    make_ $u new-$u >/dev/null || true; done
heir() {    # heir NAME
    out=$(h look $1 new-$1); show
    check "$1: nothing arrives, no contact, no archive" eval 'is "arrives at the first sign-in: []" && is "roster: []" && is "archive: []"'
    check "$1: nobody who asked the old one after the deletion asks the new one" is "asked to be seen by: []"
    check "$1: no keys, bookmarks, avatar, vCard, private storage nor block list" \
        eval 'is "bookmarks and keys: []" && is "vcard: []" && is "private: []" && is "blocked: []" && ! grep "^pep: " <<<"$out" | grep -E "avatar|axolotl|urn:xmpp:bookmarks" >/dev/null'
    check "$1: no rights in the old one's room, nor in bob's for members" eval '! grep -E "room: let in as (owner|admin|member)" <<<"$out" >/dev/null'
    check "$1: is not let into the room for members, and follows none" eval 'is "the room for members: not let in (registration-required)" && is "follows: []"'
}
heir zoe
check "the old password does not sign in" eval '! grep -q accepted <<<"$(c mechs zoe@$DOMAIN old-zoe SCRAM-SHA-256)"'
check "nor the old device's token" eval '[ -n "$tok" ] && grep -q "^token login: refused" <<<"$(c tokenlogin zoe@$DOMAIN "$tok" phone)"'
out=$(in_net /t/uploads-s3.py get http://localhost:5445 < "$state/sent")
if [ $SERVER = ejabberd ]; then check "the old one's file is gone ($(head -1 <<<"$out" | cut -c1-90))" eval '[ -s "$state/sent" ] && ! grep -q " 200 " <<<"$out"'
else check "the old one's file is there still, for those who have its link" grep -q " 200 " <<<"$out"; fi
out=$(ENGINE=$ENGINE COMPOSE="$COMPOSE" scripts/quota.sh $DOMAIN get zoe 2>&1 || true)
[ $SERVER = openfire ] || check "and is not the new one's: she has used nothing ($(cut -c1-160 <<<"$out"))" grep -q '"files":{[^}]*"used":0' <<<"$out"
out=$(quota files zoe 1 --delete); check "nor can the new one's name reach it ($(all_of zoe))" eval '[ "$(all_of zoe)" = "\"older_than_days\":0,\"files\":0,\"bytes\":0" ] && grep -q "\"files\":0,\"bytes\":0,\"deleted\":true" <<<"$out"'
[ $SERVER = ejabberd ] || check "it is nobody's ($(all_of --nobody))" [ "$(all_of --nobody)" = '"older_than_days":0,"files":1,"bytes":200000' ]
heir yan
if [ $SERVER = prosody ]; then     # docs/accounts.md: a room whose only owner is gone
    ctl shell "muc:room('zoe-room@conference.$DOMAIN'):set_affiliation(true, 'zoe@$DOMAIN', 'owner')" >/dev/null || true
    out=$(h look zoe new-zoe); check "the administrator can give the old one's room an owner, and its history is there" grep -q "^the old one's own room: let in as owner; its archive: .*said in zoe's own room" <<<"$out"
fi
# --- the new one lives: bob writes, she answers; the old phone hears nothing
for u in zoe yan; do c send bob@$DOMAIN old-bob $u@$DOMAIN "for the new $u" >/dev/null; done; sleep 8
check "what is written to the new ones rings no phone of the old ones' ($before, then $(rung old-zoe); yan's $yan, then $(rung old-yan))" \
    eval '[ "$(rung old-zoe)" = "$before" ] && [ "$(rung old-yan)" = "$yan" ]'
c fenable zoe@$DOMAIN new-zoe push.$DOMAIN new-phone offline $demo >/dev/null
c send bob@$DOMAIN old-bob zoe@$DOMAIN "once more" >/dev/null; sleep 8
check "her own phone rings, and still not the old one ($(rung new-phone); $(rung old-zoe))" eval '[ "$(rung new-phone)" -ge 1 ] && [ "$(rung old-zoe)" = "$before" ]'
compose restart $SERVER >/dev/null 2>&1; wait_for 240 up || true
c send bob@$DOMAIN old-bob zoe@$DOMAIN "after a restart" >/dev/null; sleep 8
check "nor after a restart ($(rung old-zoe))" [ "$(rung old-zoe)" = "$before" ]
out=$(h befriend zoe new-zoe bob old-bob); show
check "she and bob can be contacts, and stay it" is "contacts: both"
out=$(compose logs --no-log-prefix $SERVER 2>&1 | grep -E $'[ \t](error\t|\\[error\\][ \t])|[Tt]raceback|[Cc]rash' | grep -v 'http_file_share.*Could not open file for reading' | head -5 || true)     # (Prosody, asked for a deleted file)
check "no error in the log${out:+ ($(cut -c1-300 <<<"$out"))}" [ -z "$out" ]
exit $fail
