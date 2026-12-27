#!/usr/bin/env bash
# The quota for files sent in chats, and an account's own limits, on a
# deployment made by make env (QUOTA_FILES=3M) and changed by quota.sh
# while it runs: the same checks for each server.
#
#   tests/upload-quota.sh [ejabberd|prosody|openfire]     IMAGE, APUSHD_IMAGE
#
# Checked: make env refuses what is no size; files to the byte of the limit,
# one byte more refused resource-constraint, wait, with a text; two asked
# at once in one session and in two at the edge, one given; twenty slots
# at once, no more than fit; an account's own limit up, down under what is
# there (nothing goes, nothing comes), unlimited, 0, the default again; an
# upload that takes longer than a slot is good for (SLOW=1, eleven minutes)
# is not cut and counts whole; a gateway's file has no limit and is in the
# list by its address; a file deleted by its uploader from another client,
# by nobody else, and its room free at once, and not at all with
# ENABLE_UPLOAD_DELETE=0; the server down and up: limits and count as before;
# files by age, counted, then deleted with the word for it; a limit on
# messages that would delete is refused without its word, and the archive
# trimmed to it with it; no account, no such limit: refused; a removed
# account's limit gone.
# MANY=100000: also how long an account of so many files takes to count.
# DOMAIN and LANE place the run; RIG_TMP (a directory on a
# memory disk) is where the databases go; KEEP=1 leaves it running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
export COMPOSE=${COMPOSE:-$ENGINE compose} PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-files-$SERVER.test} IP=127.0.0.1
project anotherim-files-$SERVER
state=$root/state/$DOMAIN
cd "$root"
: "${IMAGE:?}" "${APUSHD_IMAGE:?}"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
client() { xmpp_client "container:$(compose ps -q "$SERVER")" "$@"; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
mem=${RIG_TMP:+$RIG_TMP/$COMPOSE_PROJECT_NAME}
wipe() { for d in "$state" ${mem:+"$mem"}; do [ ! -d "$d" ] || rm -rf "$d" 2>/dev/null || as_root rm -rf "$d"; done; }
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe; rm -rf "$work"
}
project_free
work=$(mktemp -d)
on_exit cleanup

service=upload.$DOMAIN components=5351
inside() { compose exec -T "$SERVER" "$@"; }
psql_() { compose exec -T postgres sh -c 'psql -v ON_ERROR_STOP=1 -qAt -U "$POSTGRES_USER" -d "$POSTGRES_DB"'; }
case $SERVER in
    ejabberd)
        settings=(REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity) stores='postgres database'
        account() { inside ejabberdctl register "$1" $DOMAIN "secret-$1" >/dev/null; }
        remove() { inside ejabberdctl unregister "$1" $DOMAIN >/dev/null; }
        # files of 400 days ago; 2 MB of archived messages for bob; the archives trimmed now
        many() {
            inside perl -e '$d = shift; $n = shift; mkdir $d; for (1..$n) { mkdir "$d/m$_"; open F, ">$d/m$_/a.jpg"; print F "0123456789"; close F }' \
                "/opt/ejabberd/upload/$(printf %s "$1" | sha1sum | cut -d' ' -f1)" "$2"; }
        old() { inside find /opt/ejabberd/upload -type f -exec touch -d '400 days ago' {} +; }
        archive() { echo "insert into archive (username, server_host, timestamp, peer, bare_peer, xml, txt, kind, nick, origin_id)
            select 'bob', '$DOMAIN', g, 'p@x.test', 'p@x.test', repeat('x', 100000), '', 'chat', '', '' from generate_series(1, 20) g" | psql_; }
        trim() { inside ejabberdctl account_quota_cleanup; } ;;
    prosody)
        settings=(SERVER=prosody REGISTRATION_INTERVAL=infinity) stores=postgres
        account() {
            local t; t=$(inside prosodyctl shell invite create_account $DOMAIN 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            client invitereg localhost 5223 $DOMAIN "$1" "secret-$1" "$t" >/dev/null
        }
        remove() { inside prosodyctl shell user delete "$1@$DOMAIN" >/dev/null; }
        many() {
            echo "insert into prosodyarchive (host, \"user\", store, key, \"when\", \"with\", type, value) select host, \"user\", store, 'm' || g, \"when\", '$1', type, value
                from (select * from prosodyarchive where store = 'uploads' limit 1) one, generate_series(1, $2) g" | psql_
            inside perl -e '($f) = glob("/var/lib/prosody/upload*/http*share/*.bin"); $f =~ s|[^/]*$||; for (1..$ARGV[0]) { open F, ">${f}m$_.bin"; print F "0123456789"; close F }' "$2"; }
        # the module keeps a sum by the entries' times, which nothing but this changes: it begins anew
        old() {
            echo "update prosodyarchive set \"when\" = \"when\" - 400*86400 where store = 'uploads'" | psql_
            inside prosodyctl shell module reload account_quota "upload.$DOMAIN" >/dev/null
        }
        archive() { echo "insert into prosodyarchive (host, \"user\", store, key, \"when\", \"with\", type, value)
            select '$DOMAIN', 'bob', 'archive', 'k' || g, g, 'p@x.test', 'xml', repeat('x', 100000) from generate_series(1, 20) g" | psql_; }
        trim() { inside prosodyctl shell quota trim $DOMAIN; } ;;
    openfire)
        settings=(SERVER=openfire) stores=postgres service=httpfileupload.$DOMAIN components=5347
        account() { inside openfirectl register "$1" "secret-$1" >/dev/null; }
        remove() { inside openfirectl unregister "$1" >/dev/null; }
        ready() { inside openfirectl status 2>/dev/null | grep '^Openfire is running' >/dev/null; }
        many() {
            echo "insert into anotherim_upload (id, owner, size, created, stored) select 'm' || g, '$1', 10, 1, true from generate_series(1, $2) g" | psql_
            inside perl -e 'for (1..$ARGV[0]) { open F, ">/var/lib/openfire/uploads/m$_"; print F "0123456789"; close F }' "$2"; }
        old() { inside sh -c 'touch -d "400 days ago" /var/lib/openfire/uploads/*'; }
        archive() { echo "insert into ofConversation (conversationID, room, isExternal, startDate, lastActivity, messageCount) values (999999, null, 0, 1, 1, 20);
            insert into ofMessageArchive (messageID, conversationID, fromJID, toJID, sentDate, body, stanza)
            select g, 999999, 'p@x.test', 'bob@$DOMAIN', g, 'x', repeat('x', 100000) from generate_series(-1000, -981) g;
            update ofMessageArchive set messageID = messageID + 1001 where conversationID = 999999" | psql_; }
        trim() { inside openfirectl quota-cleanup; } ;;
    *) echo "tests/upload-quota.sh: no server is called $SERVER"; exit 2 ;;
esac
command -v ready >/dev/null || ready() { client offer localhost 5223 $DOMAIN 2>/dev/null | grep '^sasl' >/dev/null; }
overlay() {     # nothing published on the host; the server's log in a file (the journal drops lines); the databases in RIG_TMP; the Delta Chat gateway's name, for the test to be
    { echo "services:"; echo "  $SERVER: {logging: {driver: $RIG_LOG}, ports: !reset []$([ $SERVER = ejabberd ] || echo ", environment: {DELTAGRAM: 1}")}"
      [ $SERVER = ejabberd ] || echo "  turn: {ports: !reset []}"
      if [ -n "$mem" ]; then
          echo "volumes:"
          for v in $stores; do
              [ -d "$mem/$v" ] || { mkdir -p "$mem/$v"; chmod 0777 "$mem/$v"; }
              echo "  $v: {driver: local, driver_opts: {type: none, o: bind, device: $mem/$v}}"
          done
      fi; } > "$state/rig.yaml"
    echo "$state/rig.yaml"
}
slots() { local u=$1; shift; out=$(client slots localhost 5223 "$u@$DOMAIN" "secret-$u" $service http://localhost:5445 "$@" 2>&1 || true); show; }
quota() { out=$("$root/scripts/quota.sh" $DOMAIN "$@" 2>&1) && rc=0 || rc=$?; show; }
files() { grep -q "\"files\":{\"limit\":$1,\"own\":$2,\"used\":$3}" <<<"$out"; }
M=1048576
full() { echo "error resource-constraint wait (Your storage for files on this server is full ($1))"; }

# --- make env
[ ! -f "$state/compose.env" ] || { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") compose down -v --remove-orphans >/dev/null 2>&1 || true; }
wipe
for s in QUOTA_FILES=lots QUOTA_FILES=1.5G QUOTA_FILES=-1 QUOTA_MESSAGES=0 QUOTA_MESSAGES=128; do
    out=$(mk env IP=$IP "${settings[@]}" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" $s 2>&1 || true)
    check "make env $s is refused, saying why, and writes nothing" eval 'matches "^make env: ${s%%=*} is " && [ ! -e "$state/settings.env" ]'
done
mk env IP=$IP "${settings[@]}" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" >/dev/null 2>&1
check "a new deployment has no limit, and says so" eval 'grep -q "UPLOAD_QUOTA=unlimited$" "$state/settings.env" && grep -q "MESSAGE_QUOTA=unlimited$" "$state/settings.env"'
mk env IP=$IP QUOTA_FILES=3M QUOTA_MESSAGES=256M >/dev/null 2>&1
mk env IP=$IP >/dev/null 2>&1
check "make env QUOTA_FILES=3M is kept by the next one" grep -q "UPLOAD_QUOTA=$((3 * M))$" "$state/settings.env"
out=$(mk env IP=$IP QUOTA_MESSAGES=128M 2>&1)
check "a lower QUOTA_MESSAGES says that messages will be deleted" matches "LOSES its oldest messages"
mk certs-selfsigned >/dev/null
export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$(overlay)
out=$(mk up 2>&1) || { show; check "make up" false; exit 1; }
check "the server answers" wait_for 240 ready
for u in ann bob carl dave eve; do account $u; done

quota get ann
check "quota.sh get: the limit of make env, nothing used; messages 128 MiB" eval \
    '[ $rc = 0 ] && files 3145728 false 0 && matches "^{\"account\":\"ann@$DOMAIN\",.*\"messages\":{\"limit\":134217728,\"own\":false,\"used\":[0-9]*},\"uploads\":{\"limit\":3145728,\"own\":false,\"used\":0}}$"'
if [ "${SLOW:-0}" = 1 ]; then
    account slow
    (client slots localhost 5223 slow@$DOMAIN secret-slow $service http://localhost:5445 $((2 * M))~660 > "$work/slow" 2>&1 || true) &
    slow=$! begun=$(date +%s)
fi

# --- to the limit and past it
slots ann $((2 * M)) $((M + 1)) $M 1
check "files to the byte of the limit, one byte more refused, and it says why" \
    has "2097152: put 201" "1048577: $(full "3 MiB")" "1048576: put 201" "1: $(full "3 MiB")"
quota get ann
check "what is used is what is stored" files 3145728 false 3145728
slots bob "2*$((2 * M))"
check "two at once in one session, room for one: one" eval '[ "$(grep -c "put 201" <<<"$out")/$(grep -cF "$(full "3 MiB")" <<<"$out")" = 1/1 ]'
for i in 1 2; do client slots localhost 5223 carl@$DOMAIN secret-carl $service http://localhost:5445 $((2 * M)) > "$work/carl$i" 2>&1 & pids[i]=$!; done
wait "${pids[1]}" || true; wait "${pids[2]}" || true
out=$(cat "$work"/carl?); show
check "two at once in two sessions: one" eval '[ "$(grep -c "put 201" <<<"$out")/$(grep -cF "$(full "3 MiB")" <<<"$out")" = 1/1 ]'
slots dave "20*$M?"
check "twenty slots at once: the three that fit" eval '[ "$(grep -c ": slot" <<<"$out")/$(grep -cF "$(full "3 MiB")" <<<"$out")" = 3/17 ]'
quota get dave
check "slots are no files" files 3145728 false 0

# --- an account's own limit, while it runs
quota set ann files 5M
check "set answers with the new limit" eval '[ $rc = 0 ] && files 5242880 true 3145728'
slots ann $((2 * M)) 1
check "up: it holds at once, to its byte" has "2097152: put 201" "1: $(full "5 MiB")"
quota set ann files 1M
check "down, under what is there: nothing is deleted" files 1048576 true 5242880
slots ann 1
check "... and nothing new is taken" has "1: $(full "1 MiB")"
quota set ann files unlimited
check "unlimited" files null true 5242880
slots ann $M
check "... takes more" has "1048576: put 201"
quota set ann files 0
slots ann 1
check "0: no uploads, with a text" has "1: error forbidden auth (This account cannot send files on this server)"
quota set ann files 7M
slots ann $((M + 1)) $M
check "what came without a limit counts under the next" has "1048577: $(full "7 MiB")" "1048576: put 201"
quota set eve files 9M
quota list
check "list: the accounts with their own" matches "\"accounts\":\[{\"account\":\"ann@$DOMAIN\",\"files\":7340032,\"uploads\":7340032},{\"account\":\"eve@$DOMAIN\",\"files\":9437184,\"uploads\":9437184}\]"
quota set nobody files 5G
check "no such account: refused, and quota.sh fails" eval '[ $rc = 1 ] && matches "There is no account nobody@$DOMAIN"'
quota set ann total 5G
check "no such limit: refused" eval '[ $rc = 1 ] && matches "files. or .messages"'
quota set ann files 5g
check "no size: refused" eval '[ $rc = 1 ] && matches "such as 500M or 5G"'

# --- a gateway's
secret=$(sed -n "s/.*DELTA_COMPONENT=.*password: *\"\{0,1\}\([A-Za-z0-9]*\).*/\1/p" "$state/secrets.env")
out=$(client compslots localhost $components delta.$DOMAIN "$secret" 7@delta.$DOMAIN $service http://localhost:5445 $((4 * M)) 2>&1 || true); show
check "a gateway's file has no limit" has "4194304: put 201"
quota list
check "... and is in the list by its address" matches "\"gateways\":\[{\"address\":\"delta.$DOMAIN\",\"files\":1,\"bytes\":4194304}\]"

# --- a file deleted by its uploader (frank: a file as large as his limit)
account frank
out=$(client delfile localhost 5223 frank@$DOMAIN secret-frank bob@$DOMAIN secret-bob $service http://localhost:5445 $((3 * M)) 2>&1 || true); show
check "deleting is announced" has "announced: yes"
check "another account may not, and the file stays" has "put: 201" "by another: error forbidden auth" "get: 200"
check "its uploader may, from another client; there is room again at once; the link is dead" \
    has "by its uploader: result" "a slot again: yes" "get after: gone"
check "once more: there is no such file" has "once more: error item-not-found cancel"
check "and the same upload cannot be sent again: it would be nobody's" has "the same upload again: refused" "get then: gone"
quota get frank
check "... nor counted" files 3145728 false 0

# --- messages
archive
quota get bob
check "bob has 2 MB of messages" matches '"messages":{"limit":134217728,"own":false,"used":20[0-9]*}'
quota set bob messages 1M
check "a limit under them is refused: it says that it deletes, and how to say yes" eval '[ $rc = 1 ] && matches "DELETES the oldest messages"'
quota get bob
check "... nothing was changed" matches '"messages":{"limit":134217728,"own":false'
quota set bob messages 1M --yes
check "... with --yes it is set" matches '"messages":{"limit":1048576,"own":true'
out=$(trim 2>&1 || true); show
quota get bob
check "... and the archive is trimmed to it, and no further" eval \
    'n=$(sed -n "s/.*\"messages\":{[^}]*\"used\":\([0-9]*\)}.*/\1/p" <<<"$out"); [ "$n" -le 1048576 ] && [ "$n" -gt 900000 ]'
quota set bob messages 0 --yes
check "0 for messages is refused" eval '[ $rc = 1 ] && matches "1M or more"'

# --- the long one, before the server goes down
if [ "${SLOW:-0}" = 1 ]; then
    left=$((begun + 630 - $(date +%s))); [ $left -le 0 ] || sleep $left
    slots slow $((M + 1))?
    check "an upload under way past its slot's time counts whole" has "1048577: $(full "3 MiB")"
    wait $slow || true
    out=$(cat "$work/slow"); show
    check "it took eleven minutes and is not cut" has "2097152: put 201"
    quota get slow
    check "... it is there whole" files 3145728 false 2097152
fi

# --- down and up
out=$(mk down 2>&1) || { show; check "make down" false; }
out=$(mk env IP=$IP ENABLE_UPLOAD_DELETE=perhaps 2>&1 || true)
check "ENABLE_UPLOAD_DELETE is yes or no" matches "^make env: ENABLE_UPLOAD_DELETE is yes or no"
mk env IP=$IP ENABLE_UPLOAD_DELETE=0 >/dev/null 2>&1; mk env IP=$IP >/dev/null 2>&1
out=$(mk up 2>&1) || show
check "the deployment down and up: the server answers" wait_for 240 ready
quota get ann
check "her limit and what she has are as before" files 7340032 true 7340032
slots ann 1
check "... and it holds" has "1: $(full "7 MiB")"

account gina
out=$(client delfile localhost 5223 gina@$DOMAIN secret-gina bob@$DOMAIN secret-bob $service http://localhost:5445 $((3 * M)) 2>&1 || true); show
check "with ENABLE_UPLOAD_DELETE=0 deleting is not announced, and her own file stays" eval \
    'has "announced: no" "put: 201" "get after: there" && matches "^by its uploader: error "'

# --- files by age
quota files ann 365
check "no file of hers is a year old" matches '"older_than_days":365,"files":0,"bytes":0,"deleted":false'
old
slots ann 1
check "files made 400 days older count as before" has "1: $(full "7 MiB")"
quota files ann
check "files by age" matches '"files":\[{"older_than_days":0,"files":5,"bytes":7340032},.*{"older_than_days":365,"files":5,"bytes":7340032}\]'
quota files ann 365
check "those older are counted, and there" eval 'matches "\"files\":5,\"bytes\":7340032,\"deleted\":false" && quota get ann && files 7340032 true 7340032'
quota files ann 365 --delete
check "... and deleted with --delete" matches '"files":5,"bytes":7340032,"deleted":true'
quota get ann
check "... they are gone" files 7340032 true 0
sleep 11     # an account that was refused is looked at again after ten seconds
slots ann $((7 * M))
check "... and there is room again" has "7340032: put 201"
quota get bob
check "another account's stay" files 3145728 false 2097152
quota set ann uploads 8M
check "its name of 202612.1 is understood" files 8388608 true 7340032
quota reset ann
check "reset: the default again" files 3145728 false 7340032
quota reset bob
check "reset: that of messages too" matches '"messages":{"limit":134217728,"own":false'
remove eve
sleep 1
quota list
check "a removed account's limit is gone" eval '! matches "eve@"'

if [ $SERVER = ejabberd ]; then
    # a second domain: hal's one limit, 3 MiB, at both upload services
    mk env IP=$IP DOMAINS=$DOMAIN,two.$DOMAIN >/dev/null 2>&1; export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$(overlay)
    out=$(mk up 2>&1) || show
    check "a second domain: the server answers" wait_for 240 ready
    account hal
    slots hal $((2 * M))
    service=upload.two.$DOMAIN slots hal $((M + 1)) $M
    check "her files at the other domain's service count with those at her own's" has "1048577: $(full "3 MiB")" "1048576: put 201"
    slots hal 1
    check "... and the other way" has "1: $(full "3 MiB")"
    quota get hal
    check "... in one sum" files 3145728 false 3145728
    quota list two.$DOMAIN
    check "... and she is no gateway there" matches '"gateways":\[\]'
    remove hal
    check "... and all of it goes with her" [ -z "$(inside find /opt/ejabberd/upload -path "*$(printf %s "hal@$DOMAIN" | sha1sum | cut -d' ' -f1)*" -type f)" ]
fi
# --- no limit for everybody, as on a new deployment, and one for one person
mk env IP=$IP QUOTA_FILES=unlimited QUOTA_MESSAGES=unlimited >/dev/null 2>&1; mk up >/dev/null 2>&1 || true
check "without limits: the server answers" wait_for 240 ready
account ivy; slots ivy $((4 * M))
check "... an account sends what it likes, past what was the limit" has "$((4 * M)): put 201"
quota get ivy
check "... and has none, by quota.sh, which counts all the same" files null false $((4 * M))
quota set ivy files 5M; slots ivy $((2 * M)) 1
check "... until she is given one: what she sent before it counts" has "$((2 * M)): $(full "5 MiB")" "1: put 201"
if [ -n "${MANY:-}" ]; then
    account many
    t() { local a; a=$(date +%s%N); "$@" >/dev/null; echo $((($(date +%s%N) - a) / 1000000)); }
    none=$(t quota get many) login=$(t slots many '1?')
    many many@$DOMAIN "$MANY"
    get=$(t quota get many) list=$(t quota list)
    sleep 11
    quota set many files 1K; first=$(t slots many 100) second=$(t slots many 100)
    quota set many files 1G; again=$(t client delfile localhost 5223 many@$DOMAIN secret-many bob@$DOMAIN secret-bob $service http://localhost:5445 10)
    echo "      ... one more file, deleted, and a slot asked again, with logins and all: $again ms"
    echo "      an account of $MANY files: quota.sh get $get ms (of none: $none ms), list $list ms; a slot, login and refusal and all, $first ms, once more $second ms (before the files: $login ms)"
fi
out=$(compose logs "$SERVER" 2>&1 | grep -iE '(\[error\]|\[critical\]| error[ 	]| ERROR ).*(quota|upload)' | grep -v 'no such file' || true); show
check "no error of the quota or the uploads in the log" [ -z "$out" ]
[ $SERVER != prosody ] || check "nor a name Prosody does not know, which it warns of each time" [ "$(compose logs prosody 2>&1 | grep -c 'non-existent global')" = 0 ]
log_clean
exit $fail
