#!/usr/bin/env bash
# Switching: a deployment with a person's data in it has its parts turned
# on one at a time, all together, off again and on again, by `make env
# <PART>=1` (or 0) and `make up`, live. The parts are read from
# components/*/component, none is named here: a part is taken when its
# description has an overlay for the server, is neither planned nor
# withdrawn, and its image (the variable its image= names, given in the
# environment) is on this machine; every other part is named with the
# reason it is left out.
#
#   tests/switch.sh [ejabberd|prosody|openfire]     IMAGE, APUSHD_IMAGE and the parts' *_IMAGE
#
# A part may have, in tests/switch/: <name>.env, more settings its make env
# needs (one line, as on make's command line), and <name>.sh with the
# functions <name>_use ADDRESS (what a person does with it; its checks) and
# <name>_still ADDRESS (that what was made by _use is still there). Without
# them the part is held to this: its address answers a user's disco#info.
# And <name>_before, before each such question: what the operator must do first
# for ann to be answered at all.
#
# The steps, and what is checked at each:
# 1. the server alone: two accounts, a contact, a message kept in the
#    archive, a room with a message in it; "the day" passes (a message each
#    way with its carbon and the archive, the earlier history, the room's
#    history, the contact).
# 2. each part on alone: it answers, its _use, the day; then off again.
# 3. all on together: each answers, the day; then make env and make up
#    again with nothing switched: nothing is taken away or started anew.
# 4. each off again, one at a time: its services are gone, make up having
#    said which containers it took away; every volume is still there; its
#    address answers an error at once (no hang); the day.
# 5. all on again: each answers, its _still, the day.
# 6. the push service off (WITH_PUSH=0) and on again: its container goes
#    and comes, its key stays, the parts are connected each time, the day.
# At every make up it is said whether the server's container was started
# anew (a restart a part should not need is for the notes, not a failure),
# and the table at the end lists them.
# DOMAIN and COMPOSE_PROJECT_NAME place the run; RIG_TMP (a directory, a
# memory disk) is where the stores of an ejabberd or Openfire deployment go; KEEP=1 leaves
# the project running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
SERVER=${1:-ejabberd}
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
DOMAIN=${DOMAIN:-switch-$SERVER.test} IP=127.0.0.1
project anotherim-switch-$SERVER
project_free
state=$root/state/$DOMAIN
cd "$root"

mk() { make --no-print-directory -s "$@" DOMAIN=$DOMAIN; }
compose() { $COMPOSE --env-file "$state/compose.env" "$@"; }
client() { xmpp_client "container:$(compose ps -q "$SERVER")" "$@"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }
cval() { sed -n "s/^$2=//p" "$root/components/$1/component" | head -1; }   # cval PART KEY
mem=${RIG_TMP:+$RIG_TMP/$COMPOSE_PROJECT_NAME}
wipe() {
    [ ! -d "$state" ] || rm -rf "$state" 2>/dev/null || as_root rm -rf "$state"
    [ -z "$mem" ] || [ ! -d "$mem" ] || rm -rf "$mem" 2>/dev/null || as_root rm -rf "$mem"
}
cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: state/$DOMAIN, project $COMPOSE_PROJECT_NAME"; return; fi
    [ -z "${COMPOSE_FILE:-}" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    wipe
}
on_exit cleanup

# --- the server's own ways: an account, its settings, the rig's overlay;
# and where it has one of its own, ready (it answers, and an account can be
# made) and makeroom ROOM TEXT (ann makes it, open to others, and writes)
case $SERVER in
    ejabberd)
        settings=(REGISTRATION_VIA=invite,captcha CAPTCHA_DIFFICULTY=1 REGISTRATION_INTERVAL=infinity)
        account() { compose exec -T ejabberd ejabberdctl register "$1" "$DOMAIN" "secret-$1" >/dev/null; }
        overlay() {     # nothing published on the host; the stores in RIG_TMP
            { echo "services:"
              echo "  ejabberd: {ports: !reset []}"
              if [ -n "$mem" ]; then
                  echo "volumes:"
                  for v in $(vols); do
                      [ -d "$mem/$v" ] || { mkdir -p "$mem/$v"; chmod 0777 "$mem/$v"; }
                      echo "  $v: {driver: local, driver_opts: {type: none, o: bind, device: $mem/$v}}"
                  done
              fi
            } > "$state/rig.yaml"
            echo "$state/rig.yaml"
        }
        # the deployment's volumes that hold a store (not a certificate's copy, the logs or the uploads)
        vols() { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") compose config --volumes 2>/dev/null | grep -vE -- '-tls$|^logs$|^uploads$' || true; } ;;
    prosody)
        # (a second account from one address within the ten minutes' default is refused)
        settings=(SERVER=prosody REGISTRATION_INTERVAL=infinity)
        account() {
            local t; t=$(compose exec -T prosody prosodyctl shell invite create_account "$DOMAIN" 2>/dev/null | sed -n 's/.*preauth=\([A-Za-z0-9_-]*\).*/\1/p')
            c invitereg "$DOMAIN" "$1" "secret-$1" "$t" >/dev/null
        }
        overlay() { echo tests/compose.prosody.yaml; } ;;
    openfire)
        settings=(SERVER=openfire)
        account() { compose exec -T openfire openfirectl register "$1" "secret-$1" >/dev/null; }
        # its plugins, the admin API that makes the accounts among them, are there some time after its ports
        ready() { compose exec -T openfire openfirectl status 2>/dev/null | grep '^Openfire is running' >/dev/null; }
        # a room is locked until its maker has sent the owner's form: nobody else comes in, and it goes with her
        makeroom() { c ownroom ann@$DOMAIN secret-ann "$1" ann "$2" >/dev/null; }
        overlay() {     # tests/openfire.sh's, with those of the parts that are on (the Telegram gateway on its fake); the stores in RIG_TMP
            local files p v; files=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env")
            printf tests/compose.openfire.yaml
            for p in tackygram; do case $files in *":compose.openfire-$p.yaml"*) printf ':tests/compose.openfire-%s.yaml' $p ;; esac; done
            [ -n "$mem" ] || return 0
            { echo "volumes:"
              for v in $(COMPOSE_FILE=$files compose config --volumes 2>/dev/null | grep -vE -- '-tls$|^openfire$'); do
                  [ -d "$mem/$v" ] || { mkdir -p "$mem/$v"; chmod 0777 "$mem/$v"; }
                  echo "  $v: {driver: local, driver_opts: {type: none, o: bind, device: $mem/$v}}"
              done; } > "$state/rig.yaml"
            printf ':%s' "$state/rig.yaml"
        } ;;
    *) echo "tests/switch.sh: no server is called $SERVER"; exit 2 ;;
esac

# --- the parts there are to switch
parts=() left=()
for f in "$root"/components/*/component; do
    p=${f%/component}; p=${p##*/}
    sw=$(cval "$p" switch); img=$(cval "$p" image)
    if why=$(cval "$p" planned) && [ -n "$why" ]; then left+=("$p: planned"); continue; fi
    if why=$(cval "$p" withdrawn) && [ -n "$why" ]; then left+=("$p: withdrawn"); continue; fi
    if why=$(cval "$p" said) && [ -n "$why" ]; then left+=("$p: chosen by $why, which tests/push-fpush.sh changes there and back"); continue; fi
    [ -z "$(cval "$p" values)" ] || { left+=("$p: its switch takes a word ($(cval "$p" values)), and tests/$p.sh turns it on, off and on again"); continue; }
    [ -z "$(cval "$p" rooms_as)" ] || { left+=("$p: the rooms' service, chosen before the first start (WITH_MUX; tests/rooms.sh)"); continue; }
    [ -n "$(cval "$p" "compose_$SERVER")" ] || { left+=("$p: no overlay for $SERVER"); continue; }
    [ -n "$(cval "$p" secret)" ] || { left+=("$p: it has no address on the server (the web client: tests/web.sh)"); continue; }
    [ "$p" != sso ] || { left+=("$p: it answers no question of a person's, and tests/sso.sh turns it off and on again"); continue; }
    [ -n "$img" ] || { left+=("$p: its description names no image"); continue; }
    eval "i=\${$img:-}"
    [ -n "$i" ] || { left+=("$p: $img is not given"); continue; }
    "$ENGINE" image inspect "$i" >/dev/null 2>&1 || { left+=("$p: its image $i is not on this machine"); continue; }
    parts+=("$p")
done
# in the parts' own order
parts=($(for p in ${parts[@]+"${parts[@]}"}; do echo "$(cval "$p" order || true) $p"; done | sort -n | sed 's/^[0-9]* *//'))
echo "      switched: ${parts[*]:-none}"
for l in ${left[@]+"${left[@]}"}; do echo "      left out: $l"; done
[ ${#parts[@]} != 0 ] || { echo "no part to switch"; exit 1; }
for p in "${parts[@]}"; do [ ! -f "$here/switch/$p.sh" ] || . "$here/switch/$p.sh"; done
sw() { cval "$1" switch; }
addr() { echo "$(cval "$1" secret | awk '{print $3}').$DOMAIN"; }     # the part's address
more() { [ ! -f "$here/switch/$1.env" ] || cat "$here/switch/$1.env"; }
images=(IMAGE="${IMAGE:?}" APUSHD_IMAGE="${APUSHD_IMAGE:?}")
for p in "${parts[@]}"; do img=$(cval "$p" image); eval "images+=(\"$img=\${$img}\")"; done

# --- make env and make up, and whether the server was started anew
restarts=()
started() { "$ENGINE" inspect -f '{{.State.StartedAt}}' "$(compose ps -q "$SERVER" 2>/dev/null)" 2>/dev/null || true; }
command -v ready >/dev/null || ready() { client offer localhost 5223 "$DOMAIN" 2>/dev/null | grep '^sasl' >/dev/null; }
command -v makeroom >/dev/null || makeroom() { c groupchat ann@$DOMAIN secret-ann "$1" ann "$2" >/dev/null; }
services() { compose ps -a --format '{{.Service}}' 2>/dev/null | sort -u | xargs; }
has_word_in() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }
volumes() { "$ENGINE" volume ls --format '{{.Name}}' | grep "^${COMPOSE_PROJECT_NAME}_" | sort | xargs; }
apply() {   # apply LABEL SETTING...: make env with them, make up; notes a restart
    local label=$1 before; shift
    before=$(started)
    [ -z "$before" ] || log_look
    out=$(mk env IP=$IP "${settings[@]}" "${images[@]}" "$@" 2>&1) || { show; check "$label: make env" false; return 1; }
    export COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"):$(overlay):$(tests/noports.sh "$state")
    out=$(mk up 2>&1) || { show; check "$label: make up" false; return 1; }
    upout=$out
    check "$label: the server answers" wait_for 240 ready
    if [ -z "$before" ]; then :
    elif [ "$(started)" = "$before" ]; then echo "      $label: the server went on running"; restarts+=("$label: no")
    else echo "      $label: the server was started anew"; restarts+=("$label: RESTARTED"); fi
}
answers() { ! command -v "${1}_before" >/dev/null || "${1}_before"; out=$(c info ann@$DOMAIN secret-ann "$(addr "$1")"); matches '^info: result'; }
on() {      # on PART LABEL: turned on, and it answers
    apply "$2" "$(sw "$1")=1" $(more "$1") || return 0
    check "$2: $(cval "$1" title) answers at $(addr "$1")" wait_for 180 answers "$1"
}
off() {     # off PART LABEL: turned off, its services gone, its address an error at once
    local had now t kept
    had=$(services) kept=$(volumes)
    apply "$2" "$(sw "$1")=0" || return 0
    now=$(services)
    gone=$(comm -23 <(tr ' ' '\n' <<<"$had") <(tr ' ' '\n' <<<"$now") | xargs)
    check "$2: its services are gone (${gone:-none went}; left: $now)" [ -n "$gone" ]
    check "$2: make up said which containers it took away, and that what they kept stays" \
        eval 'grep -q "^make up: taking away the containers of .*${gone%% *}.*their volumes) stays" <<<"$upout"'
    check "$2: every volume is still there ($(wc -w <<<"$kept"))" [ "$(volumes)" = "$kept" ]
    t=$(date +%s)
    out=$(timeout 60 "$ENGINE" run --rm --network "container:$(compose ps -q "$SERVER")" -v "$here/xmpp-client.py:/c.py:ro,Z" \
        "$PYTHON_IMAGE" python3 /c.py info localhost 5223 ann@$DOMAIN secret-ann "$(addr "$1")" 2>&1 || true)
    t=$(( $(date +%s) - t ))
    check "$2: $(addr "$1") answers an error, not a hang ($(tail -1 <<<"$out" | cut -c1-80), ${t} s)" \
        eval 'matches "^info: error" && [ "$t" -lt 45 ]'
}
day() {     # day LABEL: a person's day passes, with what was there before
    out=$(client xchat 5223 ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob localhost localhost localhost 2>&1 || true)
    check "$1: a message each way, its carbon, the archive" \
        eval 'matches "^bob (localhost) got alice.s (localhost) message: yes" && matches "got its carbon: yes" && matches "archive with bob through localhost: a2b b2a"'
    out=$(c recv ann@$DOMAIN secret-ann 1; c mammuc bob@$DOMAIN secret-bob room@conference.$DOMAIN bob; c roster ann@$DOMAIN secret-ann)
    check "$1: the first day's message, the room's history and her contact are there" \
        eval 'matches "^archived bob@.*the first day" && matches "^archived room@.*hello room" && has "contact bob@$DOMAIN Bob"'
    [ "$fail" = 0 ] || [ -n "${shown:-}" ] || { shown=1; show; }
}

# --- 1. the server alone, a person's data in it
[ ! -f "$state/compose.env" ] || { COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env") compose down -v --remove-orphans >/dev/null 2>&1 || true; }
wipe
zero=(); for p in "${parts[@]}"; do zero+=("$(sw "$p")=0"); done
mk env IP=$IP "${settings[@]}" "${images[@]}" >/dev/null 2>&1 || true   # the state directory, for the certificate
mk certs-selfsigned >/dev/null
apply "the server alone" "${zero[@]}"
account ann; account bob
out=$(c roster ann@$DOMAIN secret-ann bob@$DOMAIN Bob)
check "a contact" has "set: result" "contact bob@$DOMAIN Bob"
c send bob@$DOMAIN secret-bob ann@$DOMAIN "the first day" >/dev/null
makeroom room@conference.$DOMAIN "hello room"
day "the server alone"

# --- 2. each part on alone, then off
for p in "${parts[@]}"; do
    on "$p" "$p alone"
    ! command -v "${p}_use" >/dev/null || "${p}_use" "$(addr "$p")"
    day "$p alone"
    apply "$p off after being alone" "$(sw "$p")=0" || true
done

# --- 3. all on together
all=(); for p in "${parts[@]}"; do all+=("$(sw "$p")=1" $(more "$p")); done
apply "all on" "${all[@]}" || true
for p in "${parts[@]}"; do check "all on: $(cval "$p" title) answers at $(addr "$p")" wait_for 180 answers "$p"; done
day "all on"
# a make env and make up with nothing switched: nothing goes, nothing is made anew
had=$(services) before=$(started)
apply "nothing switched" || true
check "nothing switched: make up takes nothing away, the services are the same, the server went on running" \
    eval '! grep -q "taking away" <<<"$upout" && [ "$(services)" = "$had" ] && [ "$(started)" = "$before" ]'

# --- 4. each off again
for p in "${parts[@]}"; do
    off "$p" "$p off"
    day "$p off"
done

# --- 5. all on again: what each kept is there
apply "all on again" "${all[@]}" || true
for p in "${parts[@]}"; do
    check "all on again: $(cval "$p" title) answers at $(addr "$p")" wait_for 180 answers "$p"
    ! command -v "${p}_still" >/dev/null || "${p}_still" "$(addr "$p")"
done
day "all on again"

# --- 6. the push service off and on (PUSH_SERVICE, on unless it is given empty)
linked() { [ "$(links "$(compose ps -q "$SERVER")")" = "$1" ]; }
n=$((${#parts[@]} + 1))
check "with the push service: all parts and it are connected ($n)" wait_for 90 linked $n
kept=$(volumes) keys=$(cd "$state/apushd" && sha256sum vapid.pem)
apply "no push service" WITH_PUSH=0 || true
check "no push service: its container is gone, the parts are connected again ($((n - 1)))" \
    eval '! has_word_in apushd "$(services)" && wait_for 90 linked $((n - 1))'
day "no push service"
apply "the push service again" PUSH_SERVICE=apushd || true
check "the push service again: connected, with the key it had ($n)" \
    eval 'has_word_in apushd "$(services)" && wait_for 90 linked $n && [ "$(cd "$state/apushd" && sha256sum vapid.pem)" = "$keys" ] && [ "$(volumes)" = "$kept" ]'
day "the push service again"

echo "      the server's container at each make up:"
printf '        %s\n' "${restarts[@]}"
[ "$fail" = 0 ] || compose logs --tail 25 2>&1 | tail -80
log_clean
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
