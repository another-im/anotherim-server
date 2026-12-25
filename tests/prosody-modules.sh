#!/usr/bin/env bash
# The package of make modules SERVER=prosody on a server somebody keeps
# himself: a clean Debian 13 with apt's own Prosody 13.0.1 (one container).
#
#   tests/prosody-modules.sh      `make test-prosody-modules`; dist/ has the package
#
# Checked: apt installs it, nothing changes in what Prosody runs; with the
# modules named as MODULES.md says each is ready, or says what it lacks (the
# quota on the internal storage, no MUC, no FAST module); a message pushed
# to a stand-in App Server, its summary opened with the device's key; a
# token's session kept from the password; a deleted name refused; a guest
# in a room and what it stored gone; another host's own anonymous logins
# (authentication = "anonymous", or a module's own that wants a token) as they
# were before the package; guests where the accounts' backend knows every
# name; guests that are in while the module is reloaded, unloaded, and
# reloaded with a fault in its file; on
# SQLite the quota refusing and trimming; the bytestreams proxy's last block; Prosody upgraded to
# packages.prosody.im's 13.0.9 under it, all of that again; the package
# removed: Prosody starts and serves as before. KEEP=1 leaves the container.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
NAME=anotherim-prosody-modules-test-$$
DOMAIN=mods.test
DEBIAN=docker.io/library/debian@sha256:7792b1f7702a86946cd518db72b6a407302c3e9bc1635634368b878189e8221c
NEW=https://packages.prosody.im/debian/pool/main/p/prosody/prosody_13.0.9-1~trixie2_amd64.deb
NEW_SHA256=d02e6ddc40c3c2914e69531d11cd0d9c2888e0d57dee379f15c80d3fd388b975
PRIV=0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20
PUB=B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=
deb=$(ls "$root"/dist/prosody-modules-anotherim_*_all.deb)
work=$(mktemp -d)
cleanup() {
    [ "${KEEP:-0}" = 1 ] && { echo "kept: $NAME"; return; }
    "$ENGINE" rm -f "$NAME-app" "$NAME" >/dev/null 2>&1 || true
    rm -rf "$work"
}
on_exit cleanup

in_() { "$ENGINE" exec -i "$NAME" "$@"; }
c() { client "$1" localhost 5223 "${@:2}" 2>&1 || true; }
matches() { grep -q -- "$1" <<<"$out"; }
log() { in_ cat /var/log/prosody/prosody.log; }
said() { grep -q -- "$1" <<<"$(log)"; }
running() { sed -n 's/^\(Prosody [0-9.]*\)$/\1/p' <<<"$(in_ prosodyctl about 2>/dev/null)"; }
up() { in_ bash -c ': < /dev/tcp/127.0.0.1/5223' 2>/dev/null; }
# this script's own doing: the fault it writes, the removed package, and what the modules say with half a configuration
LOG_EXPECTED=('a fault in the file' 'Unable to load module' 'does nothing, no account is limited: it needs storage' \
    'guests_services is empty' 'does nothing: it needs mod_sasl2_fast')
restart() {     # Prosody as its unit runs it, its log afresh
    log_look log
    in_ sh -c 'kill "$(cat /run/prosody/prosody.pid 2>/dev/null)" 2>/dev/null; sleep 2; rm -f /var/log/prosody/*
        install -d -o prosody -g prosody /run/prosody; setpriv --reuid prosody --regid prosody --init-groups prosody -F >/dev/null 2>&1 &'
    wait_for 30 up || true
    sleep 1
}
configure() {   # configure GLOBAL HOST-MODULES YES-HOST-MODULES: the test's domain
    in_ sh -c 'cat > /etc/prosody/conf.d/mods.cfg.lua' <<CFG
c2s_direct_tls_ports = { 5223 }
password_hash = "SHA-256"
allow_registration = true
registration_invite_only = false
component_ports = { 5347 }
proxy65_ports = { 7777 }
certificates = "certs"
$1
VirtualHost "$DOMAIN"
    modules_enabled = { "mam"; "sasl2"; "sasl2_bind2"; "sasl2_sm"; "sasl2_fast"; "tombstones"; $2 }
    guests_services = { "conference.$DOMAIN" }
    guests_pow = 1
Component "conference.$DOMAIN" "muc"
    muc_room_default_persistent = true
    muc_room_locking = false
Component "proxy.$DOMAIN" "proxy65"
    proxy65_address = "127.0.0.1"
Component "push.$DOMAIN"
    component_secret = "rig"
-- somebody's own anonymous host (a Jitsi Meet's guests), nothing of ours on it
VirtualHost "anon.$DOMAIN"
    authentication = "anonymous"
-- and one whose own module asks an anonymous login for a token (as Jitsi Meet's does)
VirtualHost "token.$DOMAIN"
    authentication = "theirs"
-- accounts whose backend says yes to every name (OAuth's, Dovecot's)
VirtualHost "yes.$DOMAIN"
    authentication = "yes"
    modules_enabled = { ${3:-} }
    guests_services = { "conference.$DOMAIN" }
    guests_pow = 1
CFG
}
OURS='"apush"; "account_quota"; "guests"; "token_session"; "tombstones_stored"; "proxy65_flush"; "message_bounds";'

"$ENGINE" run -d --name "$NAME" --cpus 2 "$DEBIAN" sleep infinity >/dev/null
in_ sh -euc 'apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends prosody prosody-modules \
    lua-dbi-sqlite3 lua-unbound curl ca-certificates openssl procps' >/dev/null 2>&1
echo "      $(in_ dpkg-query -W prosody prosody-modules | xargs)"
in_ sh -euc "cd /etc/prosody/certs; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 -subj /CN=$DOMAIN \
    -addext subjectAltName=DNS:$DOMAIN,DNS:anon.$DOMAIN,DNS:token.$DOMAIN,DNS:yes.$DOMAIN -keyout $DOMAIN.key -out $DOMAIN.crt 2>/dev/null; chgrp prosody $DOMAIN.key; chmod 0640 $DOMAIN.key"

# a file somebody has edited: else the upgrade below puts the other package's
# there, which includes no conf.d
in_ sh -c 'echo "-- edited here" >> /etc/prosody/prosody.cfg.lua'

# somebody's own mechanism under the same name, which refuses
in_ sh -c 'cat > /usr/lib/prosody/modules/mod_auth_theirs.lua' <<'LUA'
local sasl = require "prosody.util.sasl";
local stock;   -- for the host above, whose handlers know no token
require "prosody.util.sasl.anonymous".init(function (_, _, f) stock = f end);
sasl.registerMechanism("ANONYMOUS", { "their_token" }, function (self, message)
	if not self.profile.their_token then return stock(self, message) end
	return "failure", "not-authorized", "a token is required";
end);
module:provides("auth", {
	user_exists = function () return nil, "nobody" end;
	get_sasl_handler = function () return sasl.new(module.host, { their_token = true, anonymous = function () return false end }) end;
});
LUA

in_ sh -c 'cat > /usr/lib/prosody/modules/mod_auth_yes.lua' <<'LUA'
local sasl = require "prosody.util.sasl";
module:provides("auth", {
	user_exists = function () return true end;
	get_sasl_handler = function () return sasl.new(module.host, { plain_test = function () return false, true end }) end;
});
LUA

# --- before: stock
configure '' ''
restart
in_ prosodyctl shell module list $DOMAIN > "$work/before"
out=$(c anon anon.$DOMAIN nopow)
check "before: a host with Prosody's own anonymous logins takes one" has "anonymous: accepted"
theirs() { out=$(c anon token.$DOMAIN nopow); has "anonymous: refused not-authorized (a token is required)"; }
check "before: a host whose own anonymous logins want a token refuses one without" theirs
"$ENGINE" cp "$deb" "$NAME:/tmp/ours.deb"
in_ sh -c 'DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends /tmp/ours.deb' >/dev/null 2>&1
check "apt installs $(basename "$deb") on $(running)" \
    [ "$(in_ dpkg-query -W -f '${Status}' prosody-modules-anotherim)" = "install ok installed" ]
restart
in_ prosodyctl shell module list $DOMAIN > "$work/after"
check "it enables nothing" cmp -s "$work/before" "$work/after"

# --- each says what it lacks
in_ sed -i 's/"sasl2"; "sasl2_bind2"; "sasl2_sm"; "sasl2_fast";//' /etc/prosody/conf.d/mods.cfg.lua
in_ mv /usr/lib/prosody/modules/mod_sasl2_fast /tmp/
in_ sed -i 's/"tombstones";/"tombstones"; "account_quota"; "token_session"; "guests";/; s/guests_services = .*/guests_services = { }/' /etc/prosody/conf.d/mods.cfg.lua
restart
check "the quota on the internal storage says what it needs, and Prosody runs" \
    eval 'said "account_quota.*does nothing, no account is limited: it needs storage" && up'
check "so do token_session without mod_sasl2_fast and guests without rooms" \
    eval 'said "token_session.*does nothing: it needs mod_sasl2_fast" && said "guests_services is empty"'
in_ mv /tmp/mod_sasl2_fast /usr/lib/prosody/modules/

# --- used
usage() { in_ prosodyctl shell quota usage "$1" | awk '$1 == "total" {print $2}'; }
use() {     # use WHAT: everything, on the Prosody that is there now
    local n=$RANDOM out guest
    configure 'storage = "sql"
sql = { driver = "SQLite3"; database = "prosody.sqlite" }
account_quota = 60000' "$OURS" '"guests"'
    restart
    for m in apush account_quota guests token_session tombstones_stored proxy65_flush message_bounds; do said "$m.*\(ready\|welcome\)" || echo "      $m is not ready"; done
    check "$1: all seven are ready" eval 'for m in apush account_quota guests token_session tombstones_stored proxy65_flush message_bounds; do
        said "$m.*\(ready\|welcome\)" || exit 1; done'
    grep -i "error" <<<"$(log)" | grep -v "certificate\|localhost" | head -5 | sed 's/^/      /' || true
    for u in ann bob gone; do in_ prosodyctl shell user create $u$n@$DOMAIN secret >/dev/null; done
    # there until the push has come, however slow the machine
    xmpp_client --name "$NAME-app" "container:$NAME" appserver localhost 5347 push.$DOMAIN rig 600 > "$work/app" 2>&1 &
    local app=$!
    wait_for 60 grep -qx ready "$work/app" || true
    c push ann$n@$DOMAIN secret bob$n@$DOMAIN Bob push.$DOMAIN tok pushModule=demo "apushEncryptionPublicKey=$PUB" >/dev/null
    c send bob$n@$DOMAIN secret ann$n@$DOMAIN "the text" >/dev/null
    wait_for 60 grep -q '^publish ' "$work/app" || true
    "$ENGINE" rm -f "$NAME-app" >/dev/null 2>&1 || true
    wait $app || true
    out=$(sed -n 's/.*apushEncrypted=\([^,]*\).*/\1/p' "$work/app" | in_ sh -c "mkdir -p /etc/prosody/apush; ln -sfn /usr/lib/prosody/modules/mod_apush /etc/prosody/apush/mod_apush
        export LUA_PATH='/usr/lib/prosody/?.lua;;' LUA_CPATH='/usr/lib/prosody/?.so;;'; [ ! -f /usr/lib/prosody/loader.lua ] || export LUA_INIT='require \"loader\"'
        lua5.4 /tmp/open.lua $PRIV" 2>&1 || true)
    sed 's/^/      /' <<<"$out" | cut -c1-200
    check "$1: a message is pushed, sealed, naming Bob" eval 'matches "\"name\":\"Bob\"" && ! grep -q "the text" "$work/app"'
    out=$(c login ann$n@$DOMAIN secret secret2)
    check "$1: a token's session may not change the password" has "password change from the token's session: error not-allowed" "the new password: accepted"
    c unregister gone$n@$DOMAIN secret >/dev/null
    out=$(c register $DOMAIN gone$n secret)
    check "$1: a deleted name is refused" matches "^register gone$n: error"
    out=$(c anon anon.$DOMAIN nopow)
    check "$1: the host with Prosody's own anonymous logins takes one as before, guests being on beside it" \
        eval 'has "anonymous: accepted" && ! said "traceback"'
    check "$1: the host whose own want a token refuses one without, and Prosody goes on" theirs
    out=$(c anon yes.$DOMAIN pow)
    check "$1: where the accounts' backend says yes to every name a guest is let in, and Prosody goes on" eval 'has "anonymous: accepted" && theirs'
    c mucroom bob$n@$DOMAIN secret room$n@conference.$DOMAIN bob >/dev/null
    out=$(c guest $DOMAIN bob$n@$DOMAIN room$n@conference.$DOMAIN - 1)
    check "$1: a guest speaks in the room and reaches nobody else" \
        has "room$n@conference.$DOMAIN message: echoed" "fence message to bob$n@$DOMAIN: error not-allowed"
    sleep 3
    guest=$(sed -n 's/^ready \(.*\)/\1/p' <<<"$out")
    check "$1: and leaves nothing ($guest)" \
        eval '[ -n "$guest" ] && [ "$(usage "$guest")" = 0 ]'
    out=$(for i in 1 2 3; do c publish1 bob$n@$DOMAIN secret urn:test:quota$i 25000; done)
    check "$1: a publish past the quota is refused" eval '[ "$(grep -c "resource-constraint" <<<"$out")" = 1 ] && [ "$(grep -c "result$" <<<"$out")" = 2 ]'
    c mamfill bob$n@$DOMAIN secret ann$n@$DOMAIN 6 5000 >/dev/null
    in_ prosodyctl shell quota trim $DOMAIN | sed 's/^/      /'
    check "$1: the archive is trimmed to it" [ "$(in_ prosodyctl shell quota usage bob$n@$DOMAIN | awk '$1 == "total" {print $2}')" -le 60000 ]
    out=$(client proxy65 localhost 5223 proxy.$DOMAIN ann$n@$DOMAIN secret2 bob$n@$DOMAIN secret 2>&1 || true)
    check "$1: a bytestream arrives to its last byte" has "relayed: 65636 bytes, the same"
    # the module reloaded, then unloaded, with guests in: one bound, one not
    c guest $DOMAIN bob$n@$DOMAIN room$n@conference.$DOMAIN - 30 plain > "$work/guest" &
    local bound=$!
    c anonidle $DOMAIN 60 > "$work/idle" &
    local idle=$!
    wait_for 120 eval 'grep -q "^ready " "$work/guest" && grep -q "^idle " "$work/idle"' || true
    in_ prosodyctl shell module reload guests $DOMAIN >/dev/null 2>&1
    sleep 2
    guest=$(sed -n 's/^ready \(.*\)/\1/p' "$work/guest")
    check "$1: guests reloaded, those that are in stay" \
        eval '[ "$(usage "$guest")" -gt 0 ] && ! grep -q "closed\|still open" "$work/idle"'
    in_ prosodyctl shell module unload guests $DOMAIN >/dev/null 2>&1
    wait $idle || true
    check "$1: guests unloaded, they are closed and leave nothing" \
        eval 'grep -q "^closed policy-violation" "$work/idle" && [ "$(usage "$guest")" = 0 ]'
    wait $bound || true
    # and a reload whose new file does not start: no module, no fence, no guests
    local file=/usr/lib/prosody/modules/mod_guests/mod_guests.lua
    in_ prosodyctl shell module load guests $DOMAIN >/dev/null 2>&1
    c anonidle $DOMAIN 50 > "$work/idle" &
    idle=$!
    wait_for 120 grep -q "^idle " "$work/idle" || true
    in_ sh -c "cp -p $file /tmp/guests.lua; echo 'error(\"a fault in the file\")' > $file"
    in_ prosodyctl shell module reload guests $DOMAIN >/dev/null 2>&1 || true
    in_ cp -p /tmp/guests.lua $file
    wait $idle || true
    check "$1: a reload of guests that fails closes those that are in" grep -q "^closed policy-violation" "$work/idle"
}
"$ENGINE" cp "$root/prosody/mod_apush/test/open.lua" "$NAME:/tmp/open.lua"
use "$(running)"

# --- Prosody upgraded beneath, then the package removed
in_ sh -euc "curl -fsSL -o /tmp/new.deb '$NEW'; echo '$NEW_SHA256  /tmp/new.deb' | sha256sum -c - >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends -o Dpkg::Options::=--force-confold /tmp/new.deb" >/dev/null 2>&1 || true
now=$(running)
check "Prosody is upgraded under it ($now), the package stays" \
    eval '[ "$now" = "Prosody 13.0.9" ] && in_ test -f /usr/lib/prosody/modules/mod_apush/mod_apush.lua'
in_ sh -c 'rm -f /var/lib/prosody/prosody.sqlite*'
use "$now"
in_ sh -c 'DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq prosody-modules-anotherim' >/dev/null 2>&1
check "removed, no file of it stays" eval '! in_ sh -c "ls -d /usr/lib/prosody/modules/mod_{apush,guests,account_quota,token_session,tombstones_stored,proxy65_flush} /usr/share/doc/prosody-modules-anotherim" >/dev/null 2>&1'
restart
check "with its modules still named Prosody runs, and says which it lacks" eval 'up && said "Unable to load module .apush."'
configure '' ''
restart
in_ prosodyctl shell module list $DOMAIN > "$work/end"
in_ prosodyctl shell user create last@$DOMAIN secret >/dev/null
out=$(c login last@$DOMAIN secret secret2)
check "without them it runs as before" eval 'has "token login: bound" && ! grep -q "apush\|guests\|quota\|token_session\|_stored\|flush" "$work/end"'
log_clean log
[ "$fail" = 0 ] || log | tail -40
exit $fail
