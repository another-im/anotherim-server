#!/usr/bin/env bash
# Somebody else's ejabberd, as an ordinary person uses it: ProcessOne's
# ejabberd 26.12-1 .deb on Debian trixie with the configuration the package
# installs (its default modules, Mnesia, the host renamed, ACME off), and, when
# packages of ours are named, with those added as their owner would add
# them: installed beside it, their READMEs' lines put at the end of the
# file. No image of ours, no make env, no apushd.
#
#   tests/ejabberd-deb.sh                        the package alone
#   tests/ejabberd-deb.sh mod-tombstones         one of ours beside it
#   tests/ejabberd-deb.sh all                    every one of ours
#
# The names: mod-apush mod-client-access mod-guests mod-tombstones
# mod-megolm mod-account-quota mod-message-bounds patch-captcha-pow. DEBS is the directory of
# our .debs (dist/, where make module-deb leaves them); EJABBERD_DEB the
# release's .deb as a file (else fetched from the address
# ejabberd/deb.Dockerfile pins, its SHA-256 checked either way).
#
# Checked: the package installs and starts with its own configuration, and
# with each package given its module loads; an account registered in band
# (the package lets the loopback register, one account in ten minutes, and
# nobody else), two more by ejabberdctl; a login
# over SASL2 with Bind 2 (no FAST token: the package's configuration has
# no mod_auth_fast); the services in disco; a
# message each way, its carbon and the archive on a second device; a
# message to someone offline delivered to a client of the older kind and
# found in the archive; a stanza-id; an upload; a room made by joining it
# and accepting its settings, a moderated message, three people in a room;
# the server stopped and started: the accounts and the archive still there
# (the package's rooms do not outlast their occupants); no line
# at error or above in the log (LOG_KNOWN, an extended regular expression,
# names those known). Pushes are tests/push-ways.sh's.
# Exit status 0 when every check holds; KEEP=1 leaves the container behind.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DEBIAN_IMAGE=$(sed -n 's/^ARG DEBIAN_IMAGE=//p' "$root/ejabberd/deb.Dockerfile")
DEB_URL=$(sed -n 's/^ARG EJABBERD_DEB_URL=//p' "$root/ejabberd/deb.Dockerfile")
DEB_SHA256=$(sed -n 's/^ARG EJABBERD_DEB_SHA256=//p' "$root/ejabberd/deb.Dockerfile")
DEBS=${DEBS:-$root/dist}
DOMAIN=deb.test
NAME=${NAME:-anotherim-server-ejabberd-deb-test-$$}
known="mod-apush mod-client-access mod-guests mod-tombstones mod-megolm mod-account-quota mod-message-bounds patch-captcha-pow"
packages=("$@")
[ "${1:-}" != all ] || read -r -a packages <<<"$known"
debs=()
for p in ${packages[@]+"${packages[@]}"}; do
    case " $known " in *" $p "*) ;; *) echo "no package of ours is called $p ($known)"; exit 2 ;; esac
    d=$(ls "$DEBS"/ejabberd-"$p"_*.deb 2>/dev/null | tail -1)
    [ -n "$d" ] || { echo "no ejabberd-$p .deb in $DEBS: make module-deb first"; exit 1; }
    debs+=("$d")
done
with() { case " ${packages[*]:-} " in *" $1 "*) return 0 ;; esac; return 1; }

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then echo "kept: container $NAME"; else
        "$ENGINE" rm -f "$NAME" >/dev/null 2>&1 || true
    fi
}
on_exit cleanup
in_box() { "$ENGINE" exec "$NAME" sh -c "$1"; }
ctl() { in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.12/bin/ejabberdctl $*'"; }
c() { local cmd=$1; shift; client "$cmd" localhost 5223 "$@" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
show() { sed 's/^/      /' <<<"$out"; }

# the server's files in memory: the database's commits are what a loaded
# machine's disk is slowest at
mounts=(--tmpfs /opt/ejabberd/database:exec,mode=1777 --tmpfs /opt/ejabberd/upload:mode=1777)
[ -z "${EJABBERD_DEB:-}" ] || mounts+=(-v "$EJABBERD_DEB:/ejabberd.deb:ro,z")
[ ${#debs[@]} = 0 ] || mounts+=(-v "$DEBS:/dist:ro,z")
"$ENGINE" run -d --name "$NAME" --memory 4g --ulimit nofile=1024:4096 ${RUN_OPTS:-} "${mounts[@]}" "$DEBIAN_IMAGE" sleep infinity >/dev/null
in_box "apt-get update -q >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends ca-certificates curl >/dev/null \
    && { [ -f /ejabberd.deb ] && cp /ejabberd.deb /tmp/ejabberd.deb || curl -fsSL -o /tmp/ejabberd.deb '$DEB_URL'; } \
    && echo '$DEB_SHA256  /tmp/ejabberd.deb' | sha256sum -c - >/dev/null \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y -q /tmp/ejabberd.deb >/dev/null 2>&1"
check "ProcessOne's ejabberd 26.12-1 installs" in_box "dpkg -s ejabberd | grep -qx 'Version: 26.12-1'"
if [ ${#debs[@]} != 0 ]; then
    out=$(in_box "dpkg -i $(printf '/dist/%s ' "${debs[@]##*/}") 2>&1 | tail -3; dpkg-query -W -f '\${Package} \${Status}\n' 'ejabberd-mod-*' 'ejabberd-patch-*' 2>/dev/null" || true)
    show
    for p in "${packages[@]}"; do
        check "ejabberd-$p installs beside it" has "ejabberd-$p install ok installed"
    done
fi

# The configuration: the package's own, its host made $DOMAIN; then, as the
# packages' READMEs ask, their lines (the modules at the end of modules:,
# the file's last section, top-level options after them).
lines=()
! with mod-apush || lines+=('  mod_apush:' '    grace_period: 120' '    deferred_max: 120' '    push_window: 20')
! with mod-client-access || lines+=('  mod_auth_fast: {}' '  mod_client_access:' '    keep_for: 30days' '    store_ip: false')
! with mod-guests || lines+=('  mod_guests:' '    services: [conference.@HOST@]')
! with mod-tombstones || lines+=('  mod_tombstones: {}')
! with mod-megolm || lines+=('  mod_megolm: {}')
! with mod-account-quota || lines+=('  mod_account_quota: {}')
! with mod-message-bounds || lines+=('  mod_message_bounds: {}')
! with mod-guests || lines+=('captcha_pow: 1' 'auth_method: [mnesia, anonymous]' 'anonymous_protocol: sasl_anon')
# the test's own line: no certificate asked of Let's Encrypt for a made-up
# domain (the package asks by itself at every start, and logs the refusal)
lines+=('acme:' '  auto: false')
printf '%s\n' ${lines[@]+"${lines[@]}"} | "$ENGINE" exec -i "$NAME" sh -c 'cat > /tmp/ours.yml'
in_box "set -e; c=/opt/ejabberd/conf/ejabberd.yml
    sed -i '/^hosts:/{n;s/^  - .*/  - $DOMAIN/}' \$c
    grep -v '^ *#' \$c | grep -v '^\$' | tail -1 | grep -q '^  '
    grep . /tmp/ours.yml >> \$c || true
    chown -R ejabberd:ejabberd /opt/ejabberd/database /opt/ejabberd/upload 2>/dev/null || true"
in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.12/bin/ejabberdctl start' >/dev/null 2>&1 || true"
up() { ctl status >/dev/null 2>&1; }
wait_for 90 up || true
what=${packages[*]:-nothing of ours}
check "ejabberd starts with the package's configuration and $what" up
up || { in_box "tail -30 /opt/ejabberd/logs/ejabberd.log" || true; exit 1; }
for p in ${packages[@]+"${packages[@]}"}; do
    case $p in mod-*) m=$(tr - _ <<<"$p")
        check "$m is loaded" [ "$(ctl restart_module $DOMAIN "$m" 2>/dev/null | tr -d '[:space:]')" = 0 ] ;;
    esac
done

# --- accounts
out=$(c register $DOMAIN ann secret-ann; c register $DOMAIN bob secret-bob)
show
check "an account registers in band (from the loopback, which is all the package lets register)" has "register ann: result"
check "and no second one from that address within ten minutes (the package's registration_timeout)" \
    matches "^register bob: error resource-constraint"
for u in bob carol; do ctl register $u $DOMAIN secret-$u >/dev/null; done
out=$(c services ann@$DOMAIN secret-ann)
show
check "a login over SASL2 with Bind 2; disco names rooms, uploads, pubsub and the proxy" \
    eval 'for s in conference upload pubsub proxy; do grep -q "^items: .*\b$s\.$DOMAIN\b" <<<"$out" || exit 1; done'

# --- messages
out=$(client xchat 5223 ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob localhost localhost localhost 2>&1 || true)
show
check "a message each way between two people online" \
    eval 'matches "^bob (localhost) got alice.s (localhost) message: yes" && [ "$(grep -c "^alice (localhost) got bob.s message: yes" <<<"$out")" = 2 ]'
check "its carbon on her second device" matches "got its carbon: yes"
check "and both in her archive, read from another session" matches "archive with bob through localhost: a2b b2a"
c send bob@$DOMAIN secret-bob carol@$DOMAIN "while you were away" >/dev/null
out=$(c classic carol@$DOMAIN secret-carol 4)
show
check "a message to someone offline is delivered to a client of the older kind at its login" matches '^message bob@.*while you were away'
out=$(c recv carol@$DOMAIN secret-carol 2)
check "and is in the archive" matches '^archived bob@.*while you were away'
out=$(c stanzaid bob@$DOMAIN secret-bob ann@$DOMAIN secret-ann "one id")
show
check "a message's stanza-id, live and the same in the archive, once" has "live: yes" "archive: once, the same id"
out=$(client upload localhost 5223 ann@$DOMAIN secret-ann upload.$DOMAIN https://localhost:5443 2>&1 || true)
show
check "a file put and read back the same" eval 'matches "^put: 201" && matches "^get through .*: 200 same"'

# --- rooms
room=room@conference.$DOMAIN
# the package's rooms are made locked and do not outlast their last
# occupant: the one who makes it accepts its settings, as clients do, and
# its history is read while somebody is in it (xmuc below)
out=$(c ownroom ann@$DOMAIN secret-ann $room ann "hello room")
show
check "a room made by joining it and accepting its settings; her message comes back with a stanza-id and an occupant id" \
    has "made: result" "echo: occupant-id yes, stanza-id yes"
out=$(c moderate ann@$DOMAIN secret-ann bob@$DOMAIN secret-bob mod@conference.$DOMAIN)
show
check "a message moderated by the owner, not by its writer, the room told, its text gone from the archive" \
    eval 'has "owner: result" "the room is told: yes" && ! matches "^other: result" && matches "^archive: the text no"'
out=$(client xmuc 5223 three@conference.$DOMAIN ann@$DOMAIN secret-ann localhost bob@$DOMAIN secret-bob localhost carol@$DOMAIN secret-carol localhost 2>&1 || true)
show
check "three people in a room see each other and each other's messages" \
    eval '[ "$(grep -c ": yes$" <<<"$out")" -ge 5 ] && ! matches ": no$"'

# --- stopped and started
ctl stop >/dev/null 2>&1 || true
ctl stopped >/dev/null 2>&1 || sleep 5
in_box "su -s /bin/sh ejabberd -c '/opt/ejabberd-26.12/bin/ejabberdctl start' >/dev/null 2>&1 || true"
check "ejabberd stopped and started" wait_for 90 up
out=$(c recv carol@$DOMAIN secret-carol 1)
check "the accounts and the archive are still there" matches "^archived bob@.*while you were away"

# --- the log
errors=$(in_box "grep -E '\\[(error|critical|alert|emergency)\\]' /opt/ejabberd/logs/ejabberd.log" | grep -vE "${LOG_KNOWN:-^$}" || true)
[ -z "$errors" ] || sed 's/^/      /' <<<"$errors" | cut -c1-400
check "ejabberd's log has no line at error or above that is not known ($(grep -c . <<<"$errors" || true))" [ -z "$errors" ]
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
