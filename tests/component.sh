#!/usr/bin/env bash
# A part is added by adding a directory: docs/components.md's worked
# example, made in a copy of this tree and taken through make show, make
# env, make dns and make check's port list, with not one line of env.sh,
# dns.sh, frame.sh or the Makefile changed. No image, no container. ~10 s.
#
#   tests/component.sh       `make test-component`
#
# The part is components/bridge: a gateway with an image, a component
# secret, a compose file of its own in its directory, a name other servers
# reach, a port, and hooks that write its env. Checked: make show lists it
# with the servers it goes with; BRIDGE=1 adds its compose file, image
# (REGISTRY's default) and lines to compose.env, its secret to secrets.env
# once, its env with that secret, its names to make dns and to the
# certificate's names; a second make env keeps it and the secret; BRIDGE=0
# takes it out; BRIDGE=2 is refused; with SERVER=prosody, for which it has
# no compose file, it is refused with the server that has; a part asking
# for a port another has is refused; a planned part is refused as not
# available yet; a withdrawn part is refused,
# taken out of a deployment that has it, and let through by the variable
# its description names; make up stops, before compose, on an image that
# does not know a setting the deployment relies on (ENABLE_FEDERATION=no), and
# goes on with one that does; in a cluster the parts run on the host
# without CLUSTER_SEED or with ENABLE_CLUSTER_PARTS=1 alone, connected to the nodes of
# CLUSTER_NODES, and make forget takes a lost node out; the tree's own scripts are
# byte for byte the repository's.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
tmp=$(mktemp -d)
[ -d "$tmp" ] || exit 1
cleanup() { cd "$tmp" && cd .. && rm -rf -- "$(basename "$tmp")"; }
on_exit cleanup
mkdir "$tmp/t" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$tmp/t"
t=$tmp/t D=part.example.org
mk() { make -C "$t" --no-print-directory -s "$@" ENGINE="${ASKED:-$here/compat/engine}" REGISTRY=registry.example.org/im 2>&1; }
line() { grep -qxF "$2" "$1"; }

mkdir "$t/components/bridge"
cat > "$t/components/bridge/component" <<'EOF'
title=the Example gateway
switch=BRIDGE
order=35
between=xmpp example
needs=component
image=BRIDGE_IMAGE
image_default=bridge:1.0
secret=BRIDGE_COMPONENT b bridge
compose_ejabberd=components/bridge/compose.yaml
compose_ejabberd_cluster=components/bridge/cluster.yaml
name=bridge federated the Example gateway, which other servers reach on 5269;
port=5555/tcp the Example gateway's API
EOF
cat > "$t/components/bridge/compose.yaml" <<'EOF'
services:
  bridge:
    image: ${BRIDGE_IMAGE:?}
    network_mode: service:ejabberd
    env_file:
      - state/${DOMAIN:?}/bridge/env
EOF
cat > "$t/components/bridge/env.sh" <<'EOF'
bridge_check() {
    bridge_mode=$(keep bridge/env BRIDGE_MODE fast)
    case $bridge_mode in fast|slow) ;; *) die "BRIDGE_MODE is fast or slow, not '$bridge_mode'" ;; esac
}
bridge_compose() { echo "BRIDGE_API_PORT=5555"; }
bridge_write() {
    mkdir -p "$state/bridge"
    (umask 077; printf '%s\n' "BRIDGE_DOMAIN=bridge.$DOMAIN" "COMPONENT_SECRET=$secret_bridge" "BRIDGE_MODE=$bridge_mode" > "$state/bridge/env")
    echo "make env: the Example gateway: bridge.$DOMAIN" >&2
}
EOF

mk env DOMAIN=plain.$D IP=192.0.2.8 >/dev/null
check "a deployment made with no choice given has no part on: no gateway, no MUX" \
    line "$t/state/plain.$D/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml
out=$(mk show)
check "make show lists it, with the server it goes with and what it needs" \
    grep -q 'BRIDGE  *the Example gateway, between xmpp and example; with ejabberd; needs of the server: a component port' <<<"$out"
out=$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=1 BRIDGE_MODE=slow)
s=$t/state/$D
check "BRIDGE=1: its compose file after the others, in its place among the parts" \
    line "$s/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/postgres.yaml:components/bridge/compose.yaml
check "its image, REGISTRY's default, and its own line in compose.env" \
    eval 'line "$s/compose.env" BRIDGE_IMAGE=registry.example.org/im/bridge:1.0 && line "$s/compose.env" BRIDGE_API_PORT=5555'
secret=$(sed -n "s/^EJABBERD_MACRO_BRIDGE_COMPONENT={bridge\.$D: {password: \(b[A-Za-z0-9]*\)}}\$/\1/p" "$s/secrets.env")
check "its secret in secrets.env, and in its env with its setting" \
    eval '[ -n "$secret" ] && line "$s/bridge/env" "COMPONENT_SECRET=$secret" && line "$s/bridge/env" BRIDGE_MODE=slow'
check "its summary line" grep -q "make env: the Example gateway: bridge.$D" <<<"$out"
out=$(mk dns DOMAIN=$D IP=192.0.2.8)
check "make dns: its A record and the servers' SRV" \
    eval 'grep -qE "^bridge +IN A +192.0.2.8$" <<<"$out" && grep -qE "^_xmpp-server._tcp.bridge +IN SRV +0 5 5269 $D\.$" <<<"$out"'
check "the certificate's names have it" grep -q "bridge.$D" <<<"$(DOMAIN=$D "$t/scripts/dns.sh" certnames)"
check "make show DOMAIN=: it is on" grep -q 'BRIDGE=yes' <<<"$(mk show DOMAIN=$D)"
mk env DOMAIN=$D IP=192.0.2.8 >/dev/null
check "a second make env keeps it, its secret and its setting" \
    eval 'grep -q "components/bridge/compose.yaml" "$s/compose.env" && line "$s/bridge/env" "COMPONENT_SECRET=$secret" && line "$s/bridge/env" BRIDGE_MODE=slow'
check "BRIDGE_MODE=odd is refused by its own check" grep -q 'BRIDGE_MODE is fast or slow' <<<"$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE_MODE=odd || true)"
check "BRIDGE=2 is refused" grep -q 'BRIDGE is yes or no' <<<"$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=2 || true)"
mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=0 >/dev/null
check "BRIDGE=0 takes its file and image out of compose.env" eval '! grep -q "bridge\|BRIDGE" "$s/compose.env"'
out=$(mk env DOMAIN=p.$D IP=192.0.2.8 SERVER=prosody BRIDGE=1 || true)
echo "      $out"
check "with SERVER=prosody, no compose file for it: refused, naming the server that has" \
    eval 'grep -q "SERVER=prosody has no BRIDGE=yes: there is no compose file for it with prosody yet" <<<"$out" && grep -q "SERVER=ejabberd does" <<<"$out" && [ ! -e "$t/state/p.$D" ]'
echo "port=5555/tcp another thing" >> "$t/components/mux/component"
out=$(mk env DOMAIN=$D IP=192.0.2.8 BRIDGE=1 WITH_MUX=yes || true)
echo "      $out"
check "two parts on one port: refused, naming both" grep -q 'port 5555/tcp is asked for twice' <<<"$out"
out=$(mk env DOMAIN=$D IP=192.0.2.8 WITH_SYNAPSE=1 || true)
check "a planned part is refused as not available yet, with what exists" \
    grep -q 'WITH_SYNAPSE=yes is not available yet: a Matrix homeserver of its own is not built' <<<"$out"
check "SERVER_MODE=matrix and mail are not there yet; xmpp is what there is" \
    eval 'for m in matrix mail; do grep -q "SERVER_MODE=$m is not there yet" <<<"$(mk env DOMAIN=m.$D IP=192.0.2.8 SERVER_MODE=$m || true)" || exit 1; done; [ ! -e "$t/state/m.$D" ] &&
          mk env DOMAIN=m.$D IP=192.0.2.8 SERVER_MODE=xmpp SERVER=prosody >/dev/null && line "$t/state/m.$D/compose.env" SERVER=prosody'
# the mail side (deltagram 0.1): the gateway and the mail server (on Prosody and Openfire it is written, and comes with those servers)
refused() {     # refused DESCRIPTION PATTERN SETTING...: make env ends with a line that has PATTERN, and nothing is written
    local d=$1 p=$2; shift 2
    out=$(mk env DOMAIN=aw.$D IP=192.0.2.8 WITH_MAIL=1 ENABLE_MAIL_FOR_STRANGERS=1 "$@" 2>&1 || true)
    check "$d" eval 'grep -qF -- "$p" <<<"$out" && [ ! -e "$t/state/aw.$D" ]'
    grep -qF -- "$p" <<<"$out" || head -3 <<<"$out"
}
refused "where strangers may make an account by a proof of work, they would send mail: the operator has to say that this is meant" 'if it is meant, say so once: ENABLE_MAIL_FOR_STRANGERS=yes' MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=0 'REGISTRATION_VIA=invite captcha'
refused "  open to everybody the same" 'if it is meant, say so once: ENABLE_MAIL_FOR_STRANGERS=yes' MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=0 REGISTRATION=open ENABLE_FEDERATION=no
refused "there is no name of its own for the mail host" 'there is no MAIL_HOSTNAME' MAIL_ADMIN=ann MAIL_HOSTNAME=mail.aw.$D
refused "nor a quota of its own" 'there is no MAIL_QUOTA' MAIL_ADMIN=ann MAIL_QUOTA=2G
refused "a mailbox the largest mail does not go into" 'QUOTA_MESSAGES is the size of a mailbox too' MAIL_ADMIN=ann QUOTA_MESSAGES=50M
refused "the account for postmaster@ and abuse@ has to be named" 'WITH_MAIL=yes needs MAIL_ADMIN'
refused "it cannot be postmaster itself" 'MAIL_ADMIN is another account' MAIL_ADMIN=postmaster
refused "nor an address of another domain" "MAIL_ADMIN is an account of aw.$D" MAIL_ADMIN=ann@other.example
refused "LEGACY_MX is gone, and make env says what is so instead" 'LEGACY_MX is gone' MAIL_ADMIN=ann LEGACY_MX=mx.old.example
refused "a smarthost by its address: its certificate could not be checked" 'MAIL_SMARTHOST is the name of a mail server and its port' MAIL_ADMIN=ann MAIL_SMARTHOST=192.0.2.9:587
refused "  a user there without a password" 'needs the password: MAIL_SMARTHOST_SECRET_FILE=' MAIL_ADMIN=ann MAIL_SMARTHOST=smtp.example.net MAIL_SMARTHOST_USER=me@example.net
refused "  a password file that is not there" 'no such readable file' MAIL_ADMIN=ann MAIL_SMARTHOST=smtp.example.net MAIL_SMARTHOST_USER=me MAIL_SMARTHOST_SECRET_FILE=/nowhere
refused "an image of the line before 0.1 is refused by its tag" 'is of the line before 0.1' MAIL_ADMIN=ann DELTAGRAM_IMAGE=registry.example.org/im/deltagram:0.0.6
refused "and 0.1.0, a tag older than 0.1" 'is of the line before 0.1' MAIL_ADMIN=ann DELTAGRAM_IMAGE=registry.example.org/im/deltagram:0.1.0
refused "a mail larger than the gateway takes" 'MAIL_SIZE is at most 128M' MAIL_ADMIN=ann MAIL_SIZE=200M
refused "a block list that is no name" 'MAIL_BLOCKLISTS is names of DNS block lists' MAIL_ADMIN=ann 'MAIL_BLOCKLISTS=zen.spamhaus.org;x'
refused "a bound on what an account sends that is none" 'MAIL_OUT_OPEN is recipients in an hour and in a day' MAIL_ADMIN=ann MAIL_OUT_OPEN=many
mkdir "$t/old"; printf '#!/bin/sh\n[ "$1" != version ] || echo 4.3.1\n' > "$t/old/podman"; chmod +x "$t/old/podman"
out=$(make -C "$t" --no-print-directory -s env DOMAIN=aw.$D IP=192.0.2.8 WITH_MAIL=1 ENABLE_MAIL_FOR_STRANGERS=1 MAIL_ADMIN=ann REGISTRY=registry.example.org/im ENGINE="$t/old/podman" 2>&1 || true)
check "Podman before 4.6 cannot make its networks: refused, and nothing written" eval 'grep -q "WITH_MAIL=yes needs Podman 4.6 or later, and this is 4.3.1" <<<"$out" && [ ! -e "$t/state/aw.$D" ]'
sed -i 's/4.3.1/4.6.0/' "$t/old/podman"
out=$(make -C "$t" --no-print-directory -s env DOMAIN=aw.$D IP=192.0.2.8 WITH_MAIL=1 ENABLE_MAIL_FOR_STRANGERS=1 REGISTRY=registry.example.org/im ENGINE="$t/old/podman" 2>&1 || true)
check "  4.6.0 passes that check (and is asked for MAIL_ADMIN next)" grep -q "needs MAIL_ADMIN" <<<"$out"
for s in ejabberd prosody openfire; do
    dg=$t/state/dg-$s.$D
    # (people come by invitation, the default: ENABLE_MAIL_FOR_STRANGERS is not asked for)
    out=$(mk env DOMAIN=dg-$s.$D IP=192.0.2.8 SERVER=$s WITH_MAIL=1 MAIL_ADMIN=ann 2>&1)
    f=compose/deltagram.yaml:compose/$s-deltagram.yaml
    check "WITH_MAIL=1 with SERVER=$s: this tree's two images, its compose file, no web mail" \
        eval 'line "$dg/compose.env" DELTAGRAM_IMAGE=registry.example.org/im/deltagram:0.1 && line "$dg/compose.env" MAILHOST_IMAGE=registry.example.org/im/deltagram-mail:0.1 && grep -q "^COMPOSE_FILE=.*:$f\$" "$dg/compose.env" && ! grep -q WITH_WEBMAIL "$dg/compose.env"'
    check "  make env says what it means: port 25, a public certificate, records, providers that block it; and the keys to back up" \
        eval 'grep -q "port 25 has to be open to the world, in and out (some hosting providers block it" <<<"$out" && grep -q "a certificate from a public CA" <<<"$out" && grep -q "make dns" <<<"$out" && grep -q "Back up state/dg-$s.$D/deltagram" <<<"$out"'
    check "  no block list is asked about anybody, and nothing is said of it" eval '! grep -qiE "MAIL_BLOCKLISTS|spamhaus" <<<"$out" && ! grep -riqE "MAIL_BLOCKLISTS|spamhaus" "$t/state/dg-$s.$D"'
    check "  no secret is printed" eval '! grep -qF -e "$(sed -n "s/^COMPONENT_SECRET=//p" "$dg/deltagram/env")" -e "$(sed -n "s/^PLAIN_COMPONENT_SECRET=//p" "$dg/deltagram/env")" <<<"$out"'
    was=$(cat "$dg/secrets.env" "$dg/deltagram/env" "$dg/mailhost/env")
    mk env DOMAIN=dg-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null 2>&1
    check "  a second make env changes nothing of it" [ "$(cat "$dg/secrets.env" "$dg/deltagram/env" "$dg/mailhost/env")" = "$was" ]
    check "  two components, each with a secret of its own, in the one map" \
        eval 'grep -qE "^EJABBERD_MACRO_DELTA_COMPONENT=\{delta.dg-$s.$D: \{password: d[A-Za-z0-9]+\}, email.dg-$s.$D: \{password: e[A-Za-z0-9]+\}\}$" "$dg/secrets.env" &&
              grep -q "^PLAIN_COMPONENT_SECRET=e" "$dg/deltagram/env" && grep -q "^COMPONENT_SECRET=d" "$dg/deltagram/env"'
    check "  the files with secrets are 0600, their directories 0700" \
        [ "$(stat -c %a "$dg/deltagram/env" "$dg/mailhost/env" "$dg/secrets.env" "$dg/deltagram" "$dg/mailhost" | xargs)" = "600 600 600 700 700" ]
    check "  the gateway's names and where it meets the mail server; the mail server's settings" \
        eval 'line "$dg/deltagram/env" DELTAGRAM_PLAIN_JID=email.dg-$s.$D && line "$dg/deltagram/env" DELTAGRAM_LMTP=unix:/run/deltagram/lmtp.sock && line "$dg/mailhost/env" "MAIL_DOMAIN=dg-$s.$D" &&
              line "$dg/mailhost/env" "MAIL_HOSTNAME=dg-$s.$D" && line "$dg/mailhost/env" MAIL_ADMIN=ann@dg-$s.$D && line "$dg/mailhost/env" XMPP_SERVER=$s:5222 && line "$dg/mailhost/env" "XMPP_TLS_NAME=dg-$s.$D"'
    zone=$(mk dns DOMAIN=dg-$s.$D IP=192.0.2.8 WITH_MAIL=1)
    check "  the zone: MX, the mail programs' SRV records, SPF, DKIM, DMARC, the PTR as a sentence" \
        eval 'grep -qE "^@ +IN MX +10 dg-$s.$D.$" <<<"$zone" && grep -qE "^_imaps._tcp +IN SRV +0 1 993 dg-$s.$D.$" <<<"$zone" && grep -qE "^_submissions._tcp +IN SRV +0 1 465 dg-$s.$D.$" <<<"$zone" &&
              grep -q "v=spf1 mx -all" <<<"$zone" && grep -q "_domainkey" <<<"$zone" && grep -q "v=DMARC1; p=quarantine" <<<"$zone" && grep -q "^; PTR: ask the hosting provider" <<<"$zone"'
    check "  make dns without WITH_MAIL=1 has no mail in it" eval '! mk dns DOMAIN=dg-$s.$D IP=192.0.2.8 | grep "IN MX" >/dev/null'
    check "  a deployment without it has none of its settings" \
        eval 'mk env DOMAIN=nodg-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null 2>&1; ! grep -rqiE "email\.|mailhost|MAIL_" "$t/state/nodg-$s.$D"'
done
check "ejabberd.yml: the listener of the two names gives each stream its own name's routes alone" \
    grep -q 'port: 5351, ip: COMPONENT_LISTEN, module: ejabberd_service, global_routes: false, hosts: DELTA_COMPONENT' "$root/ejabberd/ejabberd.yml"
check "Prosody: the second name's secret" grep -q "^EMAIL_SECRET=e" "$t/state/dg-prosody.$D/prosody.env"
check "Openfire: the second name's secret, and the mail server named as the one its login limits leave alone" \
    eval 'grep -q "^EMAIL_SECRET=e" "$t/state/dg-openfire.$D/openfire.env" && line "$t/state/dg-openfire.$D/settings.env" SIGN_IN_HOSTS=mailhost.'
dg=$t/state/dg-ejabberd.$D
echo "SPAM_FILTER=none" >> "$dg/mailhost/env"; echo "DELTAGRAM_MEMORY=128MiB" >> "$dg/deltagram/env"
mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 QUOTA_MESSAGES=2G MAIL_SIZE=50M MAIL_OUT_OPEN=50/200 'MAIL_BLOCKLISTS=zen.spamhaus.org=127.0.0.[2..11], bl.example.net' > "$tmp/dgbl" 2>&1; mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 >/dev/null 2>&1
check "a mailbox of the size QUOTA_MESSAGES says and a mail's size in bytes, on both sides, the bound on what an account sends, and lines added by hand are kept" \
    eval 'line "$dg/mailhost/env" MAIL_QUOTA=2147483648 && line "$t/state/dg-prosody.$D/mailhost/env" MAIL_QUOTA=1073741824 && line "$dg/mailhost/env" MAIL_SIZE=52428800 && line "$dg/deltagram/env" DELTAGRAM_MEDIA_MAX=52428800 && line "$dg/mailhost/env" SPAM_FILTER=none && line "$dg/deltagram/env" DELTAGRAM_MEMORY=128MiB && line "$dg/deltagram/env" DELTAGRAM_OUT_OPEN=50/200'
check "  a typed unlimited is none on the mailbox, and stays so" eval 'mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 QUOTA_MESSAGES=unlimited >/dev/null 2>&1 && mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 >/dev/null 2>&1 && line "$dg/mailhost/env" MAIL_QUOTA=0'
o=dgq.$D; mk env DOMAIN=$o IP=192.0.2.8 QUOTA_MESSAGES=300M >/dev/null 2>&1; mk env DOMAIN=$o IP=192.0.2.8 WITH_MAIL=1 MAIL_ADMIN=ann > "$tmp/dgq" 2>&1
check "  a size given before mail was turned on holds, and the 1 GiB is not spoken of" eval 'line "$t/state/$o/mailhost/env" MAIL_QUOTA=314572800 && ! grep -q "a mailbox holds 1 GiB" "$tmp/dgq"'
o=dgr.$D; out=$(mk env DOMAIN=$o IP=192.0.2.8 WITH_MAIL=1 MAIL_ADMIN=ann 2>&1); mk env DOMAIN=$o IP=192.0.2.8 >/dev/null 2>&1
check "  none given: 1 GiB, said in a line, the chats without a limit, and so at the next make env" \
    eval 'line "$t/state/$o/mailhost/env" MAIL_QUOTA=1073741824 && [ "$(grep -c "a mailbox holds 1 GiB" <<<"$out")" = 1 ] && grep -q "MESSAGE_QUOTA=unlimited" "$t/state/$o/settings.env"'
sizes=$t/state/$o/mailhost/quota/sizes
qs() { printf '#!/bin/sh\necho %s\n' "'$1'" > "$tmp/qcompose"; chmod +x "$tmp/qcompose"; COMPOSE="$tmp/qcompose" "$t/scripts/quota.sh" $o "${@:2}" >/dev/null 2>&1; }
j() { echo "{\"account\":\"$1@$o\",\"files\":{\"limit\":null,\"own\":false,\"used\":0},\"messages\":{\"limit\":$2,\"own\":$3,\"used\":5}}"; }
qs "$(j ann 5368709120 true)" set ann messages 5G; qs "$(j bob null true)" set bob messages unlimited; qs "$(j ann2 1048576 true)" set ann2 messages 1M
check "  quota.sh for one person: her mailbox's size, unlimited too" \
    [ "$(cat "$sizes")" = "$(printf '%s:::::::userdb_quota_storage_size=%sB\n' ann@$o 5368709120 bob@$o 0 ann2@$o 1048576)" ]
qs "$(j joann 2097152 true)" set joann messages 2M; qs "$(j ann null false)" reset ann messages
check "  taken back: the others' stay" [ "$(cut -d: -f1 "$sizes" | paste -sd' ')" = "bob@$o ann2@$o joann@$o" ]
check "  the server's list, whole, when make env finds it running" eval '(state=$t/state/$o; . "$root/components/deltagram/quota.sh"; dg_sizes "{\"accounts\":[{\"account\":\"eve@$o\",\"files\":7},{\"account\":\"i]d{a@$o\",\"messages\":9000000},{\"account\":\"kim@$o\",\"files\":1,\"messages\":null}],\"gateways\":[]}") &&
    [ "$(sed "s/:.*=/ /" "$sizes" | paste -sd" ")" = "i]d{a@$o 9000000B kim@$o 0B" ]'
# --- free-name.sh: a deleted account's name, on each server: the parts first, the server last, and nothing when one of them refuses
cat > "$tmp/fcompose" <<'EOF'
#!/bin/sh
shift 2; [ "$1" != config ] || { printf '%s\n' mux mux-b-example mux-tls tackygram; exit 0; }
shift 2; echo "$*" >> "$0.log"; d=$(cat "$0.d")
case $* in
    *list_tombstones*) printf 'ann\t2026-12-01T00:00:00Z\nboth\t2026-12-01T00:00:00Z\n' ;;
    *registered_users*|*"openfirectl users") [ ! -e "$0.silent" ] || exit 1; printf 'admin\nboth\n'; [ ! -e "$0.taken" ] || echo ann ;;
    *"tombstones list"*) [ ! -e "$0.taken" ] || w=' has an account all the same'; printf "| ann@%s 2026-12-01T00:00:00Z ${w:-}\n| both@%s 2026-12-01T00:00:00Z has an account all the same\n" "$d" "$d" ;;
    *"openfirectl tombstones") printf 'ann\nboth\n' ;;
    *"quota files ann@"*|*"quota-files ann") echo '{"account":"ann","files":[{"older_than_days":0,"files":12,"bytes":5},{"older_than_days":30,"files":7,"bytes":3}]}' ;;
    *remove_tombstone*|*"tombstones free"*|*"openfirectl free"*) [ ! -e "$0.refuses" ] || { echo "Not freed: the table archive"; exit 1; } ;;
    "mailhost adapter aside"*) [ ! -e "$0.old" ] && echo '{"since": 100}' || echo '{}' ;;
    "mailhost stat"*) [ ! -e "$0.down" ] && echo 101 || echo 100 ;;
    "tackygram "*) [ ! -e "$0.old" ] || { echo "usage: main.tcl ?-option value ...?"; exit 2; } ;;
esac
EOF
chmod +x "$tmp/fcompose"
fn() { : > "$tmp/fcompose.log"; echo $o > "$tmp/fcompose.d"; out=$(COMPOSE="$tmp/fcompose" "$t/scripts/free-name.sh" $o "$@" 2>&1 </dev/null) && rc=0 || rc=$?; did=$(grep -vE 'list|tombstones$|users|quota.files' "$tmp/fcompose.log" || true); }
for s in ejabberd prosody openfire; do
    o=fn-$s.$D; mk env DOMAIN=$o IP=192.0.2.8 SERVER=$s WITH_MUX=yes WITH_TELEGRAM=1 TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x >/dev/null
    case $s in ejabberd) f="ejabberd ejabberdctl remove_tombstone_parts_done ann $o" ;; prosody) f="prosody prosodyctl shell tombstones free ann@$o parts-done" ;; openfire) f="openfire openfirectl free ann parts-done" ;; esac
    a="tackygram tackygram forget -jid ann@$o" m="mux mux forget -data /var/lib/mux -jid ann@$o"
    fn ann --yes; check "free-name.sh on $s: Telegram's link and every MUX's rights, then the name" \
        eval '[ $rc = 0 ] && [ "$(tail -1 <<<"$did")" = "$f" ] && [ "$(sort <<<"$did")" = "$(printf "%s\n" "$a" "$m" "mux-b-example $m" "$f" | sed "s/^mux-b-example mux/mux-b-example/" | sort)" ]'
    [ $s != ejabberd ] || check "  its server's own command knows that they are on" line "$t/state/$o/settings.env" "EJABBERD_MACRO_BY_ADDRESS=[mux,tackygram]"
    fn both --yes; check "  a name that has an account: nothing is done" eval '[ $rc = 1 ] && [ -z "$did" ] && grep -q "has an account" <<<"$out"'
    [ $s = prosody ] || { touch "$tmp/fcompose.silent"; fn ann --yes; rm "$tmp/fcompose.silent"
        check "  no answer to who has an account is no \"nobody\": nothing is done" eval '[ $rc = 1 ] && [ -z "$did" ] && grep -q "does not say who has an account" <<<"$out"'; }
    : > "$tmp/fcompose.log"; rm -f "$tmp/fasked"
    (for _ in $(seq 100); do ! grep -q "The name again" "$tmp/fasked" 2>/dev/null || break; sleep 0.1; done; touch "$tmp/fcompose.taken"; echo ann) |
        COMPOSE="$tmp/fcompose" "$t/scripts/free-name.sh" $o ann > "$tmp/fasked" 2>&1 && rc=0 || rc=$?
    rm "$tmp/fcompose.taken"; did=$(grep -vE 'list|tombstones$|users|quota.files' "$tmp/fcompose.log" || true)
    check "  somebody gets the name while the question stands: nothing is done" eval '[ $rc = 1 ] && [ -z "$did" ] && grep -q "The name again.*ann@$o has an account" "$tmp/fasked"'
    touch "$tmp/fcompose.refuses"; fn ann --yes; rm "$tmp/fcompose.refuses"
    check "  the server does not free it: that is said, with its reason" eval '[ $rc = 1 ] && grep -q "the server did not free the name: Not freed: the table archive" <<<"$out"'
    fn zed --yes; check "  one that was nobody's: neither" eval '[ $rc = 1 ] && [ -z "$did" ] && grep -q "no deleted account had the name" <<<"$out"'
    fn ann; check "  not without the name typed again, and it says what goes" eval '[ $rc = 1 ] && [ -z "$did" ] && grep -q "the link to Telegram" <<<"$out"'
    [ $s = ejabberd ] || check "  how many files stay is said before the name is asked for, and what deletes them" \
        eval 'sed "/The name again/,\$d" <<<"$out" | grep "^12 files that ann@$o sent stay.*quota.sh $o files ann@$o 0 --delete" >/dev/null'
    touch "$tmp/fcompose.old"; fn ann --yes; rm "$tmp/fcompose.old"
    check "  a gateway that cannot end the link: the name stays shut, and the newer image is named" eval '[ $rc = 1 ] && ! grep -qxF "$f" <<<"$did" && grep -q "TACKYGRAM_IMAGE=.*" <<<"$out" && grep -q "stays shut" <<<"$out"'
    fn ann --yes --leave tackygram --leave mux; check "  every part left out: the name alone, by the command that frees it all the same" [ $rc = 0 -a "$did" = "$f" ]
    mk env DOMAIN=$o IP=192.0.2.8 WITH_TELEGRAM=0 >/dev/null
    fn ann --yes; check "  Telegram off, its links kept: refused" eval '[ $rc = 1 ] && [ -z "$did" ] && grep -q "is off now.*--leave tackygram" <<<"$out"'
    fn ann --yes --leave tackygram; check "  and freed with the word for it" eval '[ $rc = 0 ] && grep -qxF "$f" <<<"$did" && ! grep -q "^tackygram" <<<"$did" && grep -q "is the next owner" <<<"$out"'
done
fn ann --yes --leave tackygram --with-rights; check "  --with-rights reaches Openfire" grep -qxF "openfire openfirectl free ann parts-done yes" <<<"$did"
o=dg-ejabberd.$D; fn ann --yes; check "mail: put aside, and the name is free when the gateway has followed" \
    eval '[ $rc = 0 ] && [ "$(head -1 <<<"$did")" = "mailhost adapter aside ann@$o" ] && [ "$(tail -1 <<<"$did")" = "ejabberd ejabberdctl remove_tombstone_parts_done ann $o" ]'
touch "$tmp/fcompose.down"; export DELTAGRAM_FOLLOWS=5; fn ann --yes; unset DELTAGRAM_FOLLOWS; rm "$tmp/fcompose.down"
check "  the gateway does not follow: the name stays shut" eval '[ $rc = 1 ] && ! grep -q remove_tombstone <<<"$did" && grep -q "has not followed.*Does it run" <<<"$out"'
touch "$tmp/fcompose.old"; fn ann --yes; rm "$tmp/fcompose.old"
check "  an older mail server, whose gateway keeps her key: it stays shut, and the newer image is named" eval '[ $rc = 1 ] && ! grep -q remove_tombstone <<<"$did" && grep -q "MAILHOST_IMAGE=" <<<"$out"'
o=plain.$D; fn ann --yes; check "  no parts: the name alone" [ $rc = 0 -a "$did" = "ejabberd ejabberdctl remove_tombstone ann $o" ]

printf 'a pass:word 1\n' > "$tmp/smtp-password"; sm=$dg/mailhost/secret/smarthost-password
out=$(mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 MAIL_SMARTHOST=smtp.example.net MAIL_SMARTHOST_USER=me@example.net MAIL_SMARTHOST_SECRET_FILE="$tmp/smtp-password" 2>&1; mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 2>&1)
check "mail out by another server: port 587 when none is given, kept by the next make env, the password in a file of its own, 0600" \
    eval 'line "$dg/mailhost/env" MAIL_SMARTHOST=smtp.example.net:587 && line "$dg/mailhost/env" MAIL_SMARTHOST_USER=me@example.net && [ "$(cat "$sm")" = "a pass:word 1" ] && [ "$(stat -c %a "$sm")" = 600 ] && grep -q "every mail leaves by smtp.example.net:587" <<<"$out"'
check "  the password is nowhere else and in no output" eval '[ "$(grep -rl "pass:word" "$dg")" = "$sm" ] && ! grep -q "pass:word" <<<"$out$(mk show DOMAIN=dg-ejabberd.$D)"'
check "  make dns says what SPF needs" eval 'mk dns DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_MAIL=1 | grep "mail leaves by smtp.example.net:587: .*include:" >/dev/null'
was=$(cat "$dg/mailhost/env"); mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 MAIL_SMARTHOST_SECRET_FILE="$tmp/smtp-password" >/dev/null 2>&1
check "  the same password again changes nothing, so make up leaves the mail server alone" [ "$(cat "$dg/mailhost/env")" = "$was" ]
sleep 1; MAIL_SMARTHOST_PASSWORD=other mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 >/dev/null 2>&1
check "  another password alone, from the environment: the mail server's settings change by a time, so that make up starts it anew" \
    eval '[ "$(cat "$sm")" = other ] && [ "$(diff <(echo "$was") "$dg/mailhost/env" | grep -c "^> MAIL_SMARTHOST_PASSWORD_OF=[0-9]*$")" = 1 ]'
mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 MAIL_SMARTHOST= >/dev/null 2>&1
check "  MAIL_SMARTHOST= ends it, the password goes" eval '! grep -q SMARTHOST "$dg/mailhost/env" && [ ! -e "$sm" ]'
mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_WEBMAIL=1 >/dev/null 2>&1; mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 >/dev/null 2>&1
check "a block list turned on: make env says who learns what, and the way back" \
    grep -q 'bl.example.net is asked about the address of every server.*MAIL_BLOCKLISTS=none turns it off' "$tmp/dgbl"
check "  as Postfix writes them, kept by the next make env; none turns them off, and that is kept" \
    eval 'line "$dg/mailhost/env" "MAIL_BLOCKLISTS=zen.spamhaus.org=127.0.0.[2..11],bl.example.net" && mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 MAIL_BLOCKLISTS=none >/dev/null 2>&1 && mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 >/dev/null 2>&1 && ! grep -q MAIL_BLOCKLISTS "$dg/mailhost/env"'
check "WITH_WEBMAIL=1: its image, its compose file and its record; the mail server knows its address" \
    eval 'line "$dg/compose.env" WEBMAIL_IMAGE=registry.example.org/im/deltagram-webmail:0.1 && grep -q "^COMPOSE_FILE=.*:compose/webmail.yaml" "$dg/compose.env" && line "$dg/mailhost/env" WEBMAIL_ADDRESS=10.254.25.3 && mk dns DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_MAIL=1 | grep -E "^webmail +IN A " >/dev/null'
out=$(mk show DOMAIN=dg-ejabberd.$D)
check "make show: who gets postmaster's mail, web mail, the three images" \
    eval 'grep -q "MAIL_ADMIN=ann" <<<"$out" && grep -q "WITH_WEBMAIL=yes" <<<"$out" && [ "$(grep -o "deltagram[a-z-]*:0.1" <<<"$out" | sort -u | wc -l)" = 3 ]'
out=$(mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_WEB=1 WEBMAIL_PORT=5446 2>&1 || true)
check "WEBMAIL_PORT on the web client's port is refused" grep -q "WEBMAIL_PORT=5446 is the web client's port" <<<"$out"
mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_WEB=1 >/dev/null 2>&1
check "  with their own ports the two go together, on no network in common" \
    eval 'line "$dg/compose.env" WEB_PORT=5446 && line "$dg/compose.env" WEBMAIL_PORT=5450 && ! grep -q "^  web:" "$t/compose/webmail.yaml"'
mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_WEB=0 >/dev/null 2>&1
mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_WEBMAIL=0 >/dev/null 2>&1
check "WITH_WEBMAIL=0 takes it away again" eval '! grep -qi webmail "$dg/compose.env" "$dg/mailhost/env"'
# a cluster: the mail side on the host that runs the parts, by a name of its own
dgc() { mk env DOMAIN=dgc$1.$D IP=192.0.2.$1 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.$1 UPLOAD_DIR="$tmp" "${@:2}" 2>&1; }
out=$(dgc 1 CLUSTER_NODES="10.0.0.1 10.0.0.2 10.0.0.3" WITH_MAIL=1 MAIL_ADMIN=ann WITH_WEBMAIL=1); s=$t/state/dgc1.$D
check "a cluster: its own compose file, and mail.<domain> as the mail server's name, in the certificate's names too" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose/deltagram.yaml:compose/deltagram-cluster.yaml:compose/webmail.yaml:state/dgc1.$D/compose.nodes.yaml" "$s/compose.env" && line "$s/compose.env" MAIL_NAME=mail.dgc1.$D && line "$s/mailhost/env" MAIL_HOSTNAME=mail.dgc1.$D &&
          line "$s/mailhost/env" MAIL_DOMAIN=dgc1.$D && line "$s/deltagram/env" MAIL_HOST=mail.dgc1.$D && grep -qw mail.dgc1.$D <<<"$(DOMAIN=dgc1.$D "$t/scripts/dns.sh" certnames)" && grep -q "mail.dgc1.$D needs a certificate" <<<"$out"'
check "  the gateway knows every node; the mail server asks this host's by its name and the others by their addresses" \
    eval 'line "$s/mailhost/env" XMPP_SERVER=ejabberd:5222,nodes:5222 && [ "$(sed -n "/^  deltagram:/,/^  [a-z]/p" "$s/compose.nodes.yaml" | grep -c nodes:10)" = 3 ] && [ "$(sed -n "/^  mailhost:/,\$p" "$s/compose.nodes.yaml" | grep -o "nodes:10[0-9.]*" | paste -sd" ")" = "nodes:10.0.0.2 nodes:10.0.0.3" ]'
dgc 1 CLUSTER_NODES=10.0.0.1 >/dev/null
check "  a cluster of one node so far: no name for others that are not there" eval 'line "$s/mailhost/env" XMPP_SERVER=ejabberd:5222 && ! grep -q "^  mailhost:" "$s/compose.nodes.yaml"'
dgc 1 CLUSTER_NODES="10.0.0.1 10.0.0.2 10.0.0.3" >/dev/null
zone=$(mk dns DOMAIN=dgc1.$D IP=192.0.2.1 NODES="192.0.2.1 192.0.2.2 192.0.2.3" WITH_MAIL=1)
check "  the zone: one address for mail., the MX and the mail programs' records to it, the PTR" \
    eval '[ "$(grep -cE "^mail +IN A " <<<"$zone")" = 1 ] && grep -qE "^mail +IN A +192.0.2.1$" <<<"$zone" && grep -qE "^mail +IN TXT +\"v=spf1 a -all\"" <<<"$zone" && grep -qE "^@ +IN MX +10 mail.dgc1.$D.$" <<<"$zone" &&
          grep -qE "^_imaps._tcp +IN SRV +0 1 993 mail.dgc1.$D.$" <<<"$zone" && grep -q "PTR.*back at mail.dgc1.$D\." <<<"$zone"'
out=$(dgc 2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 SQL_PASSWORD=x WITH_MAIL=1 MAIL_ADMIN=ann)
check "  on another host of it no mail runs, no key is made and none of it is announced, and the certificate names it all the same" \
    eval '! grep -q "is now the mail server" <<<"$out" && [ ! -e "$t/state/dgc2.$D/deltagram/key" ] && ! grep -q "^COMPOSE_FILE=.*deltagram" "$t/state/dgc2.$D/compose.env" && grep -qw mail.dgc2.$D <<<"$(DOMAIN=dgc2.$D "$t/scripts/dns.sh" certnames)"'
check "  a single server has no such name" eval '! grep -q "mail\.dg-ejabberd" <<<"$(DOMAIN=dg-ejabberd.$D "$t/scripts/dns.sh" certnames)" && line "$dg/compose.env" MAIL_NAME=dg-ejabberd.$D'
echo "admin root" > "$dg/reserved-names"
check "an own list of reserved names without those that speak for the domain is refused" grep -q "reserved-names lacks administrator" <<<"$(mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 2>&1 || true)"
echo "admin administrator webmaster hostmaster postmaster abuse" > "$dg/reserved-names"
check "  and with them taken" mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8
out=$(mk env DOMAIN=dg-ejabberd.$D IP=192.0.2.8 WITH_MAIL=0 2>&1)
check "WITH_MAIL=0 says what stays, and that the MX record has to change" eval 'grep -q "The mailboxes, the queue, the gateway.s store and the keys stay" <<<"$out" && grep -q "Change the MX record" <<<"$out"'
check "WITH_MAIL=0 turns it off, its files and the map kept" \
    eval '! grep -qi "deltagram\|mail" "$dg/compose.env" && [ -s "$dg/deltagram/key" ] && grep -q "email.dg-ejabberd.$D" "$dg/secrets.env"'
# a deployment of 0.0.6, as that line's make env left it: its image, its env without the mail server
old=$t/state/dgold.$D
mk env DOMAIN=dgold.$D IP=192.0.2.8 >/dev/null 2>&1
mkdir -p "$old/deltagram"; echo 0123 > "$old/deltagram/key"; echo pem > "$old/deltagram/dkim.pem"; echo 'v=DKIM1; k=rsa; p=OLD' > "$old/deltagram/dkim.txt"
printf '%s\n' "DELTAGRAM_DOMAIN=delta.dgold.$D" "MAIL_DOMAIN=dgold.$D" COMPONENT_SECRET=dx LEGACY_MX=mx.old.example "SMARTHOST=smtp.old.example:465 gw:p:1" > "$old/deltagram/env"
sed -i 's|^COMPOSE_FILE=.*|&:compose/deltagram.yaml:compose/ejabberd-deltagram.yaml|' "$old/compose.env"; echo DELTAGRAM_IMAGE=registry.example.org/im/deltagram:0.0.6 >> "$old/compose.env"
check "a deployment on 0.0.6: MAIL_ADMIN is asked for first" grep -q 'needs MAIL_ADMIN' <<<"$(mk env DOMAIN=dgold.$D IP=192.0.2.8 ENABLE_MAIL_FOR_STRANGERS=1 2>&1 || true)"
out=$(mk env DOMAIN=dgold.$D IP=192.0.2.8 MAIL_ADMIN=ann ENABLE_MAIL_FOR_STRANGERS=1 2>&1)
check "  it is taken over: this tree's image, its keys as they were, the old settings gone, the old queue marked to be looked at once more" \
    eval 'line "$old/compose.env" DELTAGRAM_IMAGE=registry.example.org/im/deltagram:0.1 && line "$old/deltagram/key" 0123 && line "$old/deltagram/dkim.pem" pem && ! grep -q "LEGACY_MX\|SMARTHOST" "$old/deltagram/env" && line "$old/deltagram/old-queue" registry.example.org/im/deltagram:0.0.6'
check "  make env says so: what ran, what is taken over, whose the MX, the certificate and the PTR are, and where the forwarded mail now stays" \
    eval 'grep -q "ran registry.example.org/im/deltagram:0.0.6, which was its own mail server" <<<"$out" && grep -q "are taken over" <<<"$out" && grep -q "The MX record, the certificate and the PTR stay dgold.$D.s" <<<"$out" && grep -q "mx.old.example now stays in mailboxes here" <<<"$out"'
check "  its smarthost goes on, with user and password" \
    eval 'line "$old/mailhost/env" MAIL_SMARTHOST=smtp.old.example:465 && line "$old/mailhost/env" MAIL_SMARTHOST_USER=gw && [ "$(cat "$old/mailhost/secret/smarthost-password")" = p:1 ] && ! grep -q "p:1" <<<"$out" && grep -q "mail still leaves by smtp.old.example:465" <<<"$out"'
mk env DOMAIN=dgold.$D IP=192.0.2.8 >/dev/null 2>&1
check "  a second make env leaves the mark for make up" [ -s "$old/deltagram/old-queue" ]
# matrigram: its place on every server, taken once it has an image
for s in ejabberd prosody openfire; do
    mk env DOMAIN=md-$s.$D IP=192.0.2.8 SERVER=$s WITH_MATRIX=1 >/dev/null
    check "WITH_MATRIX=1 with SERVER=$s and no image given: the released one" \
        grep -qx 'MATRIGRAM_IMAGE=.*/matrigram:0\.1' "$t/state/md-$s.$D/compose.env"
    mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null
    check "  a deployment without it has no trace of it, no secret either" \
        eval '! grep -rqi "matrigram\|MATRIX_COMPONENT\|MATRIX_SECRET" "$t/state/mg-$s.$D" && [ ! -e "$t/state/mg-$s.$D/matrigram" ]'
    mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s WITH_MATRIX=1 MATRIGRAM_IMAGE=registry.example.org/own/matrigram:1 >/dev/null
    mk env DOMAIN=mg-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null
    pw=$(sed -n 's/^EJABBERD_MACRO_MATRIX_COMPONENT=.*password: \([A-Za-z0-9]*\).*/\1/p' "$t/state/mg-$s.$D/secrets.env")
    f=$([ $s = ejabberd ] && echo compose/matrigram.yaml || echo compose/matrigram.yaml:compose/$s-matrigram.yaml)
    port=$([ $s = openfire ] && echo 5347 || echo 5352)
    check "  with an image it is on and stays on: its map and secret" \
        eval 'grep -q "^EJABBERD_MACRO_MATRIX_COMPONENT={matrix.mg-$s.$D: {password: x[A-Za-z0-9]*}}$" "$t/state/mg-$s.$D/secrets.env"' &&
    check "  its compose file, its image" \
        eval 'grep -q "^COMPOSE_FILE=.*:$f" "$t/state/mg-$s.$D/compose.env" && line "$t/state/mg-$s.$D/compose.env" MATRIGRAM_IMAGE=registry.example.org/own/matrigram:1'
    check "  its one JSON file: the domain, its own secret, the server's component listener on $port" \
        eval 'python3 -c "
import json,sys
c=json.load(open(sys.argv[1]))
assert c[\"domain\"]==sys.argv[2] and c[\"secret\"]==sys.argv[3] and c[\"xmpp\"]==[sys.argv[5]+\":\"+sys.argv[4]], c
assert set(c)=={\"domain\",\"secret\",\"xmpp\",\"accounts\",\"upload_hosts\",\"matrix\"} and c[\"accounts\"]==\"all\", c
assert c[\"upload_hosts\"]==[\"upload.\"+sys.argv[2]+\":443\"], c
assert c[\"matrix\"]=={\"store\":\"/var/lib/matrigram/store\",\"listen\":\"0.0.0.0:8448\",\"certificate\":\"/run/tls/cert.pem\",
    \"certificate_key\":\"/run/tls/key.pem\",\"allow_networks\":[\"192.0.2.8/32\"]}, c" "$t/state/mg-$s.$D/matrigram/config.json" mg-$s.$D "$pw" $port $s'
    out=$(mk show DOMAIN=mg-$s.$D)
    check "  make show: on, matrix among the protocols, whom it federates with, its image" \
        eval 'grep -q "WITH_MATRIX=yes" <<<"$out" && grep -q "protocols  *xmpp matrix" <<<"$out" && grep -q "the Matrix gateway (matrigram): with every Matrix server" <<<"$out" && grep -q "own/matrigram:1" <<<"$out"'
done
mk env DOMAIN=mg-prosody.$D IP=192.0.2.8 UPLOAD_URL=https://files.example.org:8443/up/ >/dev/null
check "the uploads' own address, with its port, is the one whose links become files in Matrix" \
    grep -q '"upload_hosts": \["files.example.org:8443"\]' "$t/state/mg-prosody.$D/matrigram/config.json"
check "SERVER=prosody: MATRIGRAM=1 in settings.env and the secret in prosody.env" \
    eval 'line "$t/state/mg-prosody.$D/settings.env" MATRIGRAM=1 && grep -q "^MATRIX_SECRET=x" "$t/state/mg-prosody.$D/prosody.env"'
check "SERVER=openfire: the same in its settings.env and openfire.env, the secret its own" \
    eval 'line "$t/state/mg-openfire.$D/settings.env" MATRIGRAM=1 && m=$(sed -n "s/^MATRIX_SECRET=\(x.*\)/\1/p" "$t/state/mg-openfire.$D/openfire.env") && [ -n "$m" ] && [ "$(grep -c "=$m\$" "$t/state/mg-openfire.$D/openfire.env")" = 1 ]'
check "ENABLE_FEDERATION=no with it is refused: Matrix federates with every server or is off" \
    grep -q 'ENABLE_FEDERATION=no and the Matrix gateway (matrigram): it would still federate with every Matrix server' <<<"$(mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 ENABLE_FEDERATION=no || true)"
# UPLOAD_PATH is for a stock ejabberd's own path alone: the entry point takes no other, and the server would not start
paths=
for u in https://files.example.net/chat/upload/ https://@HOST@/u/ https://files.example.net/files/ https://@HOST@:5443/upload/ https://old.example.net/upload; do
    mk env DOMAIN=up.$D IP=192.0.2.8 UPLOAD_URL=$u >/dev/null; paths+="$(sed -n 's/^UPLOAD_PATH=//p' "$t/state/up.$D/settings.env")|"
done
check "UPLOAD_URL: /upload/ is served by the server itself; another path is the operator's proxy's ($paths)" [ "$paths" = "|||upload|upload|" ]
# whether make up would make the container anew
mg_hash() { (cd "$t" && ${COMPOSE:-$ENGINE compose} --env-file state/mg-ejabberd.$D/compose.env config --hash matrigram 2>/dev/null); }
if (cd "$t" && ${COMPOSE:-$ENGINE compose} version) >/dev/null 2>&1; then
    h0=$(mg_hash); mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 >/dev/null; h1=$(mg_hash)
    mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 UPLOAD_URL=https://files.example.org/up/ >/dev/null; h2=$(mg_hash)
    mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.9 >/dev/null; h3=$(mg_hash)
    mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.9 MATRIX_ACCOUNTS=known >/dev/null; h4=$(mg_hash)
    check "a new configuration is a new container at make up (the uploads' address, IP, MATRIX_ACCOUNTS); the same one is not" \
        eval '[ -n "$h0" ] && [ "$h0" = "$h1" ] && [ "$(printf "%s\\n" "$h1" "$h2" "$h3" "$h4" | sort -u | wc -l)" = 4 ]'
else echo "      (no compose here: whether a new configuration makes a new container was not looked at)"; fi
mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 MATRIX_ACCOUNTS=known >/dev/null
mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 >/dev/null
check "MATRIX_ACCOUNTS=known is kept, and another word refused" \
    eval 'grep -q "\"accounts\": \"known\"" "$t/state/mg-ejabberd.$D/matrigram/config.json" && grep -q "MATRIX_ACCOUNTS is all or known" <<<"$(mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 MATRIX_ACCOUNTS=some || true)"'
mkdir -p "$t/up"
mk env DOMAIN=mc.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 CLUSTER_NODES="10.0.0.1 10.0.0.2" UPLOAD_DIR="$t/up" WITH_MATRIX=1 MATRIGRAM_IMAGE=registry.example.org/own/matrigram:1 >/dev/null
check "in a cluster: a file of its own, every node in its configuration, its own host's name in the links" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose/matrigram.yaml" "$t/state/mc.$D/compose.env" && python3 -c "
import json,sys
c=json.load(open(sys.argv[1]))
assert c[\"xmpp\"]==[\"10.0.0.1:5352\",\"10.0.0.2:5352\"] and c[\"matrix\"][\"public_url\"]==\"https://matrix.\"+sys.argv[2]+\":8448\", c" "$t/state/mc.$D/matrigram/config.json" mc.$D'
check "  make dns there names that host for Matrix servers; on one host it has nothing of Matrix" \
    eval 'grep -qE "^_matrix-fed._tcp +IN SRV +0 5 8448 matrix.mc.$D.\$" <<<"$(mk dns DOMAIN=mc.$D IP=192.0.2.8 NODES="192.0.2.8 192.0.2.9")" && ! grep -q "_matrix" <<<"$(mk dns DOMAIN=mg-ejabberd.$D IP=192.0.2.8 WITH_MATRIX=1)"'
check "  and the certificate names it there, not on one host" \
    eval 'grep -w "matrix.mc.$D" <<<"$(DOMAIN=mc.$D "$t/scripts/dns.sh" certnames)" >/dev/null && ! grep "matrix\." <<<"$(DOMAIN=mg-ejabberd.$D "$t/scripts/dns.sh" certnames)" >/dev/null'
mgf() { mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 ENABLE_FEDERATION=no "$@" || true; }
for w in yes 1 ON; do
    check "  ENABLE_MATRIX_FEDERATION=$w says it is meant: taken, and kept" \
        eval '! grep -q "Nothing was written\|it would still federate" <<<"$(mgf ENABLE_MATRIX_FEDERATION=$w)" && grep -qx ENABLE_MATRIX_FEDERATION=1 "$t/state/mg-ejabberd.$D/compose.env"'
done
check "  ENABLE_MATRIX_FEDERATION=no is refused beside it" grep -q "it would still federate" <<<"$(mgf ENABLE_MATRIX_FEDERATION=no)"
check "  another word is refused" grep -q "ENABLE_MATRIX_FEDERATION is yes or no" <<<"$(mgf ENABLE_MATRIX_FEDERATION=perhaps)"
mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 ENABLE_FEDERATION=yes FEDERATION_DOMAINS= ENABLE_MATRIX_FEDERATION=no >/dev/null || true
check "make up does not start an Openfire image that does not know matrix.<domain>" \
    grep -q 'make up: WITH_MATRIX=yes is set, and the image .* does not know that setting' <<<"$(mk up COMPOSE="echo compose-would-run" DOMAIN=mg-openfire.$D || true)"
mk env DOMAIN=mg-ejabberd.$D IP=192.0.2.8 WITH_MATRIX=0 >/dev/null
check "WITH_MATRIX=0 turns it off; its file and its secret stay" \
    eval '! grep -q matrigram "$t/state/mg-ejabberd.$D/compose.env" && [ -f "$t/state/mg-ejabberd.$D/matrigram/config.json" ] && grep -q MATRIX_COMPONENT "$t/state/mg-ejabberd.$D/secrets.env"'
check "ejabberd.yml has an empty map for the listener of a deployment without it" \
    grep -q '^  MATRIX_COMPONENT: {}$' "$root/ejabberd/ejabberd.yml"
# the telephone: its place on every server, its settings, off and on again
# named WORD DIR: a file there has WORD; not by chance in a random secret or a key
named() { find "$2" -type f -exec cat {} + | sed -E 's/[A-Za-z0-9+\/=]{20,}//g' | grep -i "$1" >/dev/null; }
for s in ejabberd prosody openfire; do
    d=tel-$s.$D st=$t/state/tel-$s.$D
    mk env DOMAIN=$d IP=192.0.2.8 SERVER=$s >/dev/null
    check "SERVER=$s without WITH_SIP=1: no trace of it, no secret either" eval '! named sip "$st" && [ ! -e "$st/sip" ]'
    out=$(mk env DOMAIN=$d IP=192.0.2.8 WITH_SIP=1 SIP_TRUNK=pbx.lan:5070 SIP_USER=u1 SIP_PASSWORD='a#b<&>c' SIP_TRANSPORT=udp 2>&1)
    pw=$(sed -n 's/^EJABBERD_MACRO_SIP_COMPONENT=.*password: \([A-Za-z0-9]*\).*/\1/p' "$st/secrets.env")
    f=$([ $s = ejabberd ] && echo compose/sip.yaml || echo compose/sip.yaml:compose/$s-sip.yaml) port=$([ $s = openfire ] && echo 5347 || echo 5353)
    check "  WITH_SIP=1: its compose file, its image, its map and secret" \
        eval 'grep -q "^COMPOSE_FILE=.*:$f" "$st/compose.env" && grep -q "^SIP_IMAGE=.*/anotherim-server-sip:" "$st/compose.env" && grep -q "^EJABBERD_MACRO_SIP_COMPONENT={sip.$d: {password: p[A-Za-z0-9]*}}$" "$st/secrets.env"'
    check "  its settings, 0600, the server's listener on $port" \
        eval 'line "$st/sip/env" COMPONENT_SECRET=$pw && line "$st/sip/env" XMPP_SERVER=$s && line "$st/sip/env" XMPP_PORT=$port && line "$st/sip/env" "SIP_PASSWORD=a#b<&>c" && [ "$(stat -c %a "$st/sip/env")" = 600 ]'
    check "  it says that emergency numbers do not work, who may call (nobody), and no password" \
        eval 'grep -q "EMERGENCY NUMBERS (112, 911 ...) DO NOT WORK" <<<"$out" && grep -q " 0 in state/$d/sip/table/people may use it" <<<"$out" && ! grep -q "a#b\|$pw" <<<"$out"'
    echo "bob@$d +37251234567 +372 1 60" >> "$st/sip/table/people"
    mk env DOMAIN=$d IP=192.0.2.8 WITH_SIP=0 >/dev/null
    check "  WITH_SIP=0: its secret stays, so that off and on again leave ejabberd running" grep -q "password: $pw" "$st/secrets.env"
    check "  WITH_SIP=0: gone from compose.env and settings.env" eval '! grep -qi "sip" "$st/compose.env" "$st/settings.env"'
    mk env DOMAIN=$d IP=192.0.2.8 WITH_SIP=1 >/dev/null
    check "  on again: the operator, the password and the people as they were" \
        eval 'line "$st/sip/env" SIP_TRUNK=pbx.lan:5070 && line "$st/sip/env" "SIP_PASSWORD=a#b<&>c" && grep -q "^bob@$d" "$st/sip/table/people"'
done
mk env DOMAIN=tel-cluster.$D IP=192.0.2.8 WITH_SIP=1 SIP_IMAGE=registry.example.org/own/anotherim-server-sip:1 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 \
    CLUSTER_NODES="10.0.0.1 10.0.0.2 10.0.0.3" ENABLE_CLUSTER_PARTS=1 UPLOAD_DIR="$tmp" >/dev/null; st=$t/state/tel-cluster.$D
check "in a cluster: its own compose file, and every node under the name it connects to" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose/sip.yaml:.*compose.nodes.yaml" "$st/compose.env" && line "$st/sip/env" XMPP_SERVER=nodes &&
          [ "$(sed -n "/^  sip:/,\$p" "$st/compose.nodes.yaml" | grep -c "nodes:10.0.0.[123]")" = 3 ]'
# (the hosts of a cluster have one domain; the two here have not, so the name in the line is changed)
line=$(sed -n "/^EJABBERD_MACRO_SIP_COMPONENT=/s/tel-cluster\./tel-cluster2./p" "$st/secrets.env"); o=$t/state/tel-cluster2.$D
mk env DOMAIN=tel-cluster2.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" >/dev/null; echo "$line" >> "$o/secrets.env"
mk env DOMAIN=tel-cluster2.$D IP=192.0.2.8 WITH_SIP=1 SIP_IMAGE=registry.example.org/own/anotherim-server-sip:1 >/dev/null
check "  another host that was given the first one's secret keeps it, and does not run the gateway" \
    eval '[ "$(grep "^EJABBERD_MACRO_SIP_COMPONENT=" "$o/secrets.env")" = "$line" ] && ! grep -q "compose.sip" "$o/compose.env"'
check "  its component port is open to the other nodes" grep -q ':5350-5354:5350-5354"' "$root/compose/cluster.yaml"
st=$t/state/$d
mk env DOMAIN=$d IP=192.0.2.8 WITH_SIP=on ENABLE_SIP_SRTP=yes ENABLE_SIP_FOLLOW=- >/dev/null
check "its switches take the words of yes and no, and the gateway reads 1 and 0" \
    eval 'line "$st/sip/env" SIP_SRTP=1 && line "$st/sip/env" SIP_FOLLOW=0 && line "$st/compose.env" WITH_SIP=1'
mk env DOMAIN=$d IP=192.0.2.8 SIP_SRTP=no >/dev/null; check "  given once, kept" line "$st/sip/env" SIP_FOLLOW=0
echo 'a${x}' > "$t/dollar"     # (a $ given to make itself is make's: it never gets here)
for bad in "SIP_TRUNK=a b" "SIP_TRANSPORT=sctp" "SIP_PASSWORD=a b" "SIP_FROM=evil.example" "SIP_FROM=0.0.0.0" "SIP_FROM=10.0.0.0/0" "SIP_FROM=192.0.2.1 ::" "SIP_IP=example.org" "SIP_RTP_PORTS=30400" "SIP_RTP_PORTS=49150-49170" "SIP_PASSWORD_FILE=/nonexistent" "SIP_PASSWORD_FILE=$t/dollar"; do
    before=$(cat "$st/sip/env"); out=$(mk env DOMAIN=$d IP=192.0.2.8 "$bad" 2>&1) && rc=0 || rc=$?
    check "$bad is refused, nothing written" eval '[ $rc != 0 ] && grep -q "make env: SIP_" <<<"$out" && [ "$before" = "$(cat "$st/sip/env")" ]'
done
# a part that is withdrawn: refused when asked for, taken from a deployment that has it, let through for a test
sed -i '$d' "$t/components/mux/component"
mk env DOMAIN=w.$D IP=192.0.2.8 BRIDGE=1 >/dev/null
printf '%s\n' 'withdrawn=the Example gateway is being replaced' 'unless=BRIDGE_TEST' >> "$t/components/bridge/component"
out=$(mk env DOMAIN=w.$D IP=192.0.2.8 BRIDGE=1 || true)
check "a withdrawn part asked for is refused with its reason, the deployment as it was" \
    eval 'grep -q "BRIDGE=yes: the Example gateway is being replaced" <<<"$out" && grep -q components/bridge "$t/state/w.$D/compose.env"'
out=$(mk env DOMAIN=w.$D IP=192.0.2.8)
check "a deployment that has it loses it at the next make env and is told so; its secret and env stay" \
    eval 'grep -q "the Example gateway is being replaced: this deployment goes on without it" <<<"$out" && ! grep -q bridge "$t/state/w.$D/compose.env" &&
          grep -q BRIDGE_COMPONENT "$t/state/w.$D/secrets.env" && [ -f "$t/state/w.$D/bridge/env" ]'
mk env DOMAIN=w.$D IP=192.0.2.8 BRIDGE=1 BRIDGE_TEST=1 >/dev/null
check "with the variable its unless= names, it is on (a test rig)" grep -q components/bridge "$t/state/w.$D/compose.env"
# the web client: one file with every server, and the server's own WebSocket in host-meta
for x in ejabberd/websocket prosody/websocket openfire/ws/; do
    s=${x%%/*} d=web-${x%%/*}.$D
    mk env DOMAIN=$d IP=192.0.2.8 SERVER=$s WITH_WEB=1 >/dev/null
    check "WITH_WEB=1 with SERVER=$s: its file, its port, and host-meta names wss://<domain>:5443/${x#*/}, readable to the container" \
        eval 'grep -q "^COMPOSE_FILE=.*:compose/web.yaml:compose/web-site.yaml$" "$t/state/$d/compose.env" && line "$t/state/$d/compose.env" WEB_PORT=5446 &&
              grep -qF "href=\"wss://$d:5443/${x#*/}\"" "$t/state/$d/web/host-meta" && python3 -c "import json,sys; assert json.load(open(sys.argv[1]))[\"links\"][0][\"href\"] == sys.argv[2]" "$t/state/$d/web/host-meta.json" "wss://$d:5443/${x#*/}" &&
              [ "$(stat -c %a "$t/state/$d/web" "$t/state/$d/web/host-meta" "$t/state/$d/web/host-meta.json" | xargs)" = "755 644 644" ]'
done
check "that path is the one ejabberd, Prosody and Openfire have it at" \
    eval 'grep -q "^      /websocket: ejabberd_http_ws" "$root/ejabberd/ejabberd.yml" && grep -q "websocket = \"/websocket\"" "$root/prosody/prosody.cfg.lua" && grep -q "WebSocket /ws/" "$root/openfire/openfire.properties"'
check "make dns gives web.<domain> an address, and the certificate need not name it" \
    eval 'grep -q "^web  *IN A  *192.0.2.8" <<<"$(mk dns DOMAIN=web-ejabberd.$D IP=192.0.2.8)" && ! grep -q "web\.web-" <<<"$(cd "$t" && DOMAIN=web-ejabberd.$D IP=192.0.2.8 scripts/dns.sh certnames)"'
out=$(mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 WEB_PORT=5445 || true)
check "WEB_PORT on the uploads' port is refused" grep -q "WEB_PORT=5445 is the uploads' port" <<<"$out"
mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 WEB_PORT=6446 >/dev/null; mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 >/dev/null
check "another WEB_PORT is kept" line "$t/state/web-ejabberd.$D/compose.env" WEB_PORT=6446
mk env DOMAIN=web-ejabberd.$D IP=192.0.2.8 WITH_WEB=0 >/dev/null
check "WITH_WEB=0 takes it out" eval '! grep -q "compose.web\|^WEB" "$t/state/web-ejabberd.$D/compose.env"'
# the operator's own compose file: last in the list, whatever make env is run for, on every server
for s in ejabberd prosody openfire; do
    d=own-$s.$D
    mk env DOMAIN=$d IP=192.0.2.8 SERVER=$s >/dev/null
    before=$(grep '^COMPOSE_FILE=' "$t/state/$d/compose.env")
    printf 'services:\n  %s:\n    labels: [own]\n' $s > "$t/state/$d/compose.local.yaml"; sum=$(cksum < "$t/state/$d/compose.local.yaml")
    mk env DOMAIN=$d IP=192.0.2.8 >/dev/null
    check "state/<domain>/compose.local.yaml with SERVER=$s: make env puts it last" line "$t/state/$d/compose.env" "$before:state/$d/compose.local.yaml"
    mk env DOMAIN=$d IP=192.0.2.9 WITH_WEB=1 >/dev/null; mk env DOMAIN=$d IP=192.0.2.9 >/dev/null
    check "  a part turned on, and make env once more: still last, once, the file untouched" \
        eval 'grep -q "^COMPOSE_FILE=.*:compose/web.yaml:compose/web-site.yaml:state/$d/compose.local.yaml$" "$t/state/$d/compose.env" && [ "$(grep -o compose.local.yaml "$t/state/$d/compose.env" | wc -l)" = 1 ] && [ "$(cksum < "$t/state/$d/compose.local.yaml")" = "$sum" ]'
    rm "$t/state/$d/compose.local.yaml"; mk env DOMAIN=$d IP=192.0.2.9 WITH_WEB=0 >/dev/null
    check "  taken away: make env leaves it out" line "$t/state/$d/compose.env" "$before"
done
# make up asks the image whether it knows a setting the deployment relies on
up() { mk up COMPOSE="echo compose-would-run" "$@" || true; }
mk env DOMAIN=u.$D IP=192.0.2.8 ENABLE_FEDERATION=no IMAGE=registry.example.org/im/older:1 >/dev/null
out=$(up DOMAIN=u.$D)
echo "      $(head -1 <<<"$out")"
check "ENABLE_FEDERATION=no on an image that does not know the setting: make up stops before compose, saying why and the ways out" \
    eval 'grep -q "make up: ENABLE_FEDERATION=no is set, and the image registry.example.org/im/older:1 does not know that setting" <<<"$out" &&
          grep -q "make image" <<<"$out" && grep -q "ENABLE_FEDERATION=yes FEDERATION_DOMAINS=" <<<"$out" && ! grep -q compose-would-run <<<"$out"'
mk env DOMAIN=u.$D IP=192.0.2.8 IMAGE=registry.example.org/im/knows:2 >/dev/null
check "on an image that knows it: make up goes on" grep -q 'compose-would-run .* up -d' <<<"$(up DOMAIN=u.$D)"
mk env DOMAIN=u.$D IP=192.0.2.8 ENABLE_FEDERATION=yes FEDERATION_DOMAINS= IMAGE=registry.example.org/im/older:1 >/dev/null
check "an image from before REGISTRATION is not started: it would let people in by its own rule" \
    eval 'out=$(up DOMAIN=u.$D); grep -q "make up: the image registry.example.org/im/older:1 is older than this tree (its .*REGISTRATION_WAYS)" <<<"$out" && ! grep -q compose-would-run <<<"$out"'
mk env DOMAIN=u.$D IP=192.0.2.8 IMAGE=registry.example.org/im/knows:2 >/dev/null
out=$(mk update COMPOSE="echo compose-would-run" DOMAIN=u.$D || true)
check "make update pulls the deployment's images first, then does make up" \
    eval '[ "$(sed -n "s/^compose-would-run .* \(pull\|up\)\( -d --remove-orphans\)\{0,1\}$/\1/p" <<<"$out" | xargs)" = "pull up" ]'
mk env DOMAIN=up.$D IP=192.0.2.8 SERVER=prosody ENABLE_FEDERATION=no IMAGE=registry.example.org/im/older-prosody:1 >/dev/null
check "the same with SERVER=prosody" grep -q 'make up: ENABLE_FEDERATION=no is set' <<<"$(up DOMAIN=up.$D)"
printf '#!/bin/sh\nexit 125\n' > "$tmp/no-engine"; chmod +x "$tmp/no-engine"
check "  an image that cannot be asked is not said to lack it" \
    grep -q 'make up: the image .* cannot be asked whether it knows ENABLE_FEDERATION' <<<"$(ASKED=$tmp/no-engine up DOMAIN=up.$D)"
# the server's container to be made anew, and others in its network (an
# operator's own component): the images first (one that
# is here is not asked for, whatever its tag), then the taking down
cat > "$tmp/podman-stub" <<EOF
#!/bin/sh
case "\$1 \${2:-}" in
    --version*) echo "podman version 0 (stub)" ;;
    "image inspect") case \$3 in *absent*) exit 1 ;; esac ;;
    pull*) echo "podman \$*" >> "$tmp/podman.log"; exit 1 ;;
    "inspect -f") cat "$tmp/netmode" ;;
    *) exec "$here/compat/engine" "\$@" ;;
esac
EOF
cat > "$tmp/recreate-stub" <<EOF
#!/bin/sh
echo "compose \$*" >> "$tmp/podman.log"
case "\$*" in
    *"config --images"*) sed -n 's/^IMAGE=//p' "\$2" ;;
    *"config --services"*) ;;
    *"ps -aq"*) echo 0123abc ;;
    *--dry-run*) echo " Container x-ejabberd-1  Recreate" ;;
    *" pull "*) ! grep -q '^IMAGE=.*\(:latest\|absent\)' "\$2" ;;    # (compose asks for a :latest that is here too)
esac
EOF
chmod +x "$tmp/podman-stub" "$tmp/recreate-stub"
pup() {     # pup IMAGE: make env with it, make up on the stand-ins; what they were asked in podman.log
    mk env DOMAIN=pu.$D IP=192.0.2.8 IMAGE=$1 >/dev/null; : > "$tmp/podman.log"
    make -C "$t" --no-print-directory -s up DOMAIN=pu.$D ENGINE="$tmp/podman-stub" COMPOSE="$tmp/recreate-stub" 2>&1
}
moves() { grep -v -e --dry-run "$tmp/podman.log" | sed -n 's/^compose .* \(down\|up\) .*/\1/p' | xargs; }
echo container:0123abc > "$tmp/netmode"
rc=0; out=$(pup registry.example.org/im/absent:1) || rc=$?
check "podman: an image that is not here and cannot be fetched: make up stops, nothing is taken down for it" \
    eval '[ $rc != 0 ] && grep -q "make up: .*nothing is stopped" <<<"$out" && [ -z "$(moves)" ]'
rc=0; out=$(pup localhost/im/own:latest) || rc=$?
check "  an image of this machine alone, called :latest: it is not asked for, and the deployment starts on it" \
    eval '[ $rc = 0 ] && [ "$(moves)" = "down up" ]'
echo bridge > "$tmp/netmode"
rc=0; out=$(pup localhost/im/own:latest) || rc=$?
check "  every container with a network of its own: nothing is taken down, make up alone" \
    eval '[ $rc = 0 ] && [ "$(moves)" = up ]'
# ENV_VARS: for the server's process alone; a name of ours is refused
for s in ejabberd prosody openfire; do
    ev=$t/state/ev-$s.$D
    evenv() { mk env DOMAIN=ev-$s.$D IP=192.0.2.8 "$@"; }
    evenv SERVER=$s "ENV_VARS=HEAP=1g A_B=x,y" >/dev/null; evenv >/dev/null
    check "ENV_VARS with SERVER=$s: in settings.env, once each, and kept" \
        eval 'line "$ev/settings.env" A_B=x,y && [ "$(grep "^HEAP=" "$ev/settings.env")" = HEAP=1g ] && line "$ev/compose.env" "ENV_VARS=HEAP=1g A_B=x,y"'
    for v in SQL_HOST=x ERLANG_COOKIE=x XMPP_DOMAIN=x EJABBERD_MACRO_X=x nothing "A=\$B"; do
        said=$(evenv "ENV_VARS=${v//\$/\$\$}" || true)
        check "  not $v" eval 'grep -q "make env: ENV_VARS" <<<"$said" && line "$ev/compose.env" "ENV_VARS=HEAP=1g A_B=x,y"'
    done
done
check "Openfire's heap is a size" grep -q "HEAP is the Java heap's bound" <<<"$(evenv ENV_VARS=HEAP=lots || true)"
# Apple's key: copied once, and what goes with it kept
ap=$t/state/ap.$D; printf '%s\n' '-----BEGIN PRIVATE KEY-----' MIIB '-----END PRIVATE KEY-----' > "$tmp/AuthKey.p8"
check "PUSH_APNS_KEY without its ids is refused, and nothing is written" \
    eval 'grep -q "with Apple.s key go PUSH_APNS_KEY_ID" <<<"$(mk env DOMAIN=ap.$D IP=192.0.2.8 PUSH_APNS_KEY="$tmp/AuthKey.p8" || true)" && [ ! -e "$ap" ]'
mk env DOMAIN=ap.$D IP=192.0.2.8 PUSH_APNS_KEY="$tmp/AuthKey.p8" PUSH_APNS_KEY_ID=ABC PUSH_APNS_TEAM_ID=TEAM PUSH_APNS_BUNDLE=org.example.app >/dev/null
cp "$ap/apushd/settings.json" "$tmp/ap.json"; mk env DOMAIN=ap.$D IP=192.0.2.8 >/dev/null
check "with them: copied, and the next make env needs none of it" \
    eval 'cmp -s "$ap/apushd/apns.p8" "$tmp/AuthKey.p8" && grep -q "\"keyId\": \"ABC\", \"teamId\": \"TEAM\"}, \"topic\": \"org.example.app\"" "$tmp/ap.json" && cmp -s "$ap/apushd/settings.json" "$tmp/ap.json"'
# the names of 202612.1 and .2: taken, said, and never beside the new one
out=$(mk env DOMAIN=on.$D IP=192.0.2.8 TACKYGRAM=1 TG_API_HASH=v3ry-secret MODE=single PUSH_SERVICE= UPLOAD_QUOTA=2G)
check "old names given: taken, each said with the new one, no secret among them" \
    eval 'for w in "TACKYGRAM is WITH_TELEGRAM now" "TG_API_HASH is TELEGRAM_API_HASH now" "MODE=single is ENABLE_CLUSTER=no now" "PUSH_SERVICE= is WITH_PUSH=no now" "UPLOAD_QUOTA is QUOTA_FILES now"; do grep -q "make env: $w" <<<"$out" || exit 1; done;
          ! grep -q v3ry-secret <<<"$out" && line "$t/state/on.$D/compose.env" WITH_PUSH=0 && line "$t/state/on.$D/tackygram/env" TG_API_HASH=v3ry-secret && line "$t/state/on.$D/settings.env" EJABBERD_MACRO_UPLOAD_QUOTA=2147483648'
check "an old name beside the new one is refused, unless they say the same" \
    eval 'grep -q "CERTS is the old name of TLS_CERTS, and both are given" <<<"$(mk env DOMAIN=on.$D IP=192.0.2.8 CERTS=acme TLS_CERTS=files || true)" && mk env DOMAIN=on.$D IP=192.0.2.8 CERTS=acme TLS_CERTS=acme >/dev/null && line "$t/state/on.$D/compose.env" TLS_CERTS=acme'
# the Telegram gateway's API id: ours, or the operator's own (a made-up pair in the place of ours: the real one is in no output)
check "components/tackygram/api holds one id and one hash, or none" \
    eval '[ "$(grep -v "^#" "$root/components/tackygram/api" | sed "s/^TELEGRAM_API_ID=[1-9][0-9]*$/id/; s/^TELEGRAM_API_HASH=[0-9a-f]\{32\}$/hash/" | paste -sd" " -)" = "id hash" ] || ! grep -qv "^#" "$root/components/tackygram/api"'
api() { printf '# a comment\nTELEGRAM_API_ID=%s\nTELEGRAM_API_HASH=%s\n' "$1" "$2" > "$t/components/tackygram/api"; }
cp "$t/components/tackygram/api" "$tmp/api.tree"
has() { line "$t/state/ta.$D/tackygram/env" "TG_API_ID=$1" && line "$t/state/ta.$D/tackygram/env" "TG_API_HASH=$2"; }
ta() { out=$(mk env DOMAIN=ta.$D IP=192.0.2.8 "$@"); shown=$(mk show DOMAIN=ta.$D); ! grep -q "0u7s\|m1ne\|1111\|2222\|7777" <<<"$out$shown"; }
api 1111 0u7s-a
check "WITH_TELEGRAM=1 alone: our API id, said without the number" eval 'ta WITH_TELEGRAM=1 && has 1111 0u7s-a && grep -q "with our API id" <<<"$out" && ! grep -q "no Telegram API credentials" <<<"$out" && grep -q "API id: ours" <<<"$shown"'
check "  kept as ours by the next make env, one mark" eval 'ta && has 1111 0u7s-a && grep -q "API id: ours" <<<"$shown" && [ "$(grep -c "API id is the default" "$t/state/ta.$D/tackygram/env")" = 1 ]'
api 2222 0u7s-b
check "  ours changed in the tree: taken by the next make env" eval 'ta && has 2222 0u7s-b && grep -q "API id: ours" <<<"$shown"'
check "  Telegram's test servers with it" eval 'ta TELEGRAM_TEST_DC=1 && has 2222 0u7s-b && line "$t/state/ta.$D/tackygram/env" TACKYGRAM_TEST_DC=1'
check "one's own goes before ours" eval 'ta TELEGRAM_API_ID=7777 TELEGRAM_API_HASH=m1ne && has 7777 m1ne && grep -q "API id: your own" <<<"$shown" && ! grep -q "our API id" <<<"$out"'
api 1111 0u7s-a
check "  and is kept" eval 'ta && has 7777 m1ne && grep -q "API id: your own" <<<"$shown" && ! grep -q "API id is the default" "$t/state/ta.$D/tackygram/env"'
sed -i '/^TG_API_/d' "$t/state/ta.$D/tackygram/env"
check "  its lines taken out: ours again" eval 'ta && has 1111 0u7s-a && grep -q "API id: ours" <<<"$shown"'
sed -i 's/^TG_API_ID=.*/TG_API_ID=7777/; s/^TG_API_HASH=.*/TG_API_HASH=m1ne/' "$t/state/ta.$D/tackygram/env"
check "  one's own written over ours by hand is kept" eval 'ta && has 7777 m1ne && grep -q "API id: your own" <<<"$shown"'
sed -i 's/^TG_API_ID=.*/TG_API_ID=7777/; s/^TG_API_HASH=.*/TG_API_HASH=/' "$t/state/ta.$D/tackygram/env"
check "half of one's own is never paired with ours" eval 'ta && has 7777 "" && grep -q "no Telegram API credentials yet" <<<"$out" && grep -q "API id: none yet" <<<"$shown"'
sed -i '/^TELEGRAM/d' "$t/components/tackygram/api"; sed -i '/^TG_API_/d' "$t/state/ta.$D/tackygram/env"
check "no default in the tree: make env asks for one's own, as before" eval 'ta && has "" "" && grep -q "no Telegram API credentials yet" <<<"$out"'
cp "$tmp/api.tree" "$t/components/tackygram/api"
for v in '1|g;s|^|x|' '1&g' '1\\2g' '$(id)'; do
    out=$(HEAP=$v mk env DOMAIN=on.$D IP=192.0.2.8 || true)
    check "HEAP=$v is taken letter for letter, and refused" eval 'grep -qF "HEAP=$v is ENV_VARS=HEAP=$v now" <<<"$out" && grep -q "^make env: ENV_VARS" <<<"$out" && ! grep -q "uid=" <<<"$out"'
done
HEAP=a/b mk env DOMAIN=on.$D IP=192.0.2.8 >/dev/null
check "and what may be one is written so" line "$t/state/on.$D/compose.env" ENV_VARS=HEAP=a/b
check "PROTOCOLS says what to give now" grep -q 'PROTOCOLS is gone. .*WITH_MAIL=yes (imap)' <<<"$(mk env DOMAIN=on.$D IP=192.0.2.8 'PROTOCOLS=xmpp imap' || true)"
# TLS_CA_BUNDLE: one file for every part that asks others by TLS, copied without the key, kept, and taken back
COMPOSE=${COMPOSE:-$ENGINE compose}; export PODMAN_COMPOSE_WARNING_LOGS=false
ca=$t/state/ca.$D parts=(UPLOAD_STORE=s3 WITH_NEXTCLOUD=1 NEXTCLOUD_SIGNIN_IMAGE=registry.example.org/x:1 WITH_SIP=1 SIP_IMAGE=registry.example.org/x:1)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=ours -keyout "$t/ca.key" -out "$t/ca.crt" 2>/dev/null
cat "$t/ca.key" "$t/ca.crt" > "$t/ca.both"
caenv() { mk env DOMAIN=ca.$D IP=192.0.2.8 "$@"; }
# who mounts it, as compose sees it: the service and its label, which is another when the file is
reads() { (cd "$t" && $COMPOSE --env-file "$ca/compose.env" config --format json) | python3 -c '
import json, sys
for n, s in sorted(json.load(sys.stdin)["services"].items()):
    if any(v["target"] == "/ca" and v["source"].endswith("/tls-ca") and v.get("read_only") for v in s.get("volumes", [])): print(n + "=" + s["labels"]["tls-ca"], end=" ")'; }
caenv >/dev/null; check "no TLS_CA_BUNDLE: no word of it" eval '! grep -q TLS_CA "$ca/compose.env" && [ ! -e "$ca/tls-ca" ]'
out=$(caenv TLS_CA_BUNDLE=/dev/null || true); check "one without a certificate is refused, nothing written" eval 'grep -q "TLS_CA_BUNDLE=/dev/null has no certificate" <<<"$out" && [ ! -e "$ca/tls-ca" ]'
caenv "${parts[@]}" >/dev/null; check "the parts that read it start without a file too" [ "$(reads)" = "nextcloud= nextcloud-cron= nextcloud-signin= s3uploads= sip= " ]
caenv TLS_CA_BUNDLE="$t/ca.both" >/dev/null; sum=$(cksum < "$t/ca.crt" | cut -d' ' -f1)
check "given: the certificate alone, readable to the containers, in the programs that ask others" \
    eval 'cmp -s "$t/ca.crt" "$ca/tls-ca/ca.pem" && [ "$(stat -c %a "$ca/tls-ca" "$ca/tls-ca/ca.pem" | xargs)" = "755 644" ] && [ "$(reads)" = "nextcloud=$sum nextcloud-cron=$sum nextcloud-signin=$sum s3uploads=$sum sip=$sum " ]'
caenv >/dev/null; check "  kept by the next make env" eval 'cmp -s "$t/ca.crt" "$ca/tls-ca/ca.pem" && line "$ca/compose.env" TLS_CA_SUM=$sum'
caenv TLS_CA_BUNDLE= >/dev/null; check "  given empty: the public ones alone again" eval '[ ! -e "$ca/tls-ca/ca.pem" ] && ! grep -q TLS_CA "$ca/compose.env" && [ "$(reads)" = "nextcloud= nextcloud-cron= nextcloud-signin= s3uploads= sip= " ]'
# UPLOAD_STORE=s3 (tests/uploads-s3.sh runs it): the part, its store and what the server is told, for each server; off again nothing of it is left
for srv in ejabberd prosody openfire; do
    up=$t/state/up.$srv.$D
    upenv() { mk env DOMAIN=up.$srv.$D IP=192.0.2.8 SERVER=$srv "$@"; }
    told=UPLOAD_STORE=s3; [ $srv != ejabberd ] || told=EJABBERD_MACRO_UPLOAD_HANDLER=mod_account_quota_http
    upenv >/dev/null
    check "$srv: no word of UPLOAD_STORE unless asked for" eval '! grep -q "UPLOAD_STORE\|S3\|s3uploads\|rustfs\|UPLOAD_HANDLER" "$up/compose.env" "$up/settings.env" && [ ! -e "$up/s3" ]'
    check "  make show: local" eval 'out=$(mk show DOMAIN=up.$srv.$D) && grep -q "^  UPLOAD_STORE *local: on the server.s disk$" <<<"$out" && ! grep -q "bucket" <<<"$out"'
    out=$(upenv UPLOAD_STORE=s3)
    check "  UPLOAD_STORE=s3: the program, the store, the server told to give out no file, and that it is one way" \
        eval 'grep -q "^COMPOSE_FILE=.*:components/s3uploads/compose.yaml:components/s3uploads/$srv.yaml:components/rustfs/compose.yaml:components/s3uploads/rustfs.yaml" "$up/compose.env" && line "$up/settings.env" $told && line "$up/compose.env" UPLOAD_STORE=s3 && line "$up/compose.env" UPLOAD_SERVER_PORT= && grep -q "This is one way" <<<"$out"'
    check "  its settings are the owner's alone" eval '[ "$(stat -c %a "$up/s3uploads/env")" = 600 ] && [ "$(stat -c %a "$up/s3/upload.env")" = 600 ]'
    check "  make show: the bucket in RustFS" grep -q "^  UPLOAD_STORE *s3: new files go to the bucket upload at http://rustfs:9000;" <<<"$(mk show DOMAIN=up.$srv.$D)"
    upenv >/dev/null; check "  kept by the next make env" line "$up/compose.env" UPLOAD_STORE=s3
    upenv UPLOAD_STORE=local >/dev/null
    check "  UPLOAD_STORE=local, no file gone yet: as before" eval '! grep -q "UPLOAD_STORE\|s3uploads\|rustfs" "$up/compose.env" "$up/settings.env"'
done
printf 'chat\nt0psecret\n' > "$tmp/s3key"; mkdir -p "$tmp/updir"; up=$t/state/upc.$D
upc() { mk env DOMAIN=upc.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 UPLOAD_DIR="$tmp/updir" "$@"; }
check "a cluster with UPLOAD_STORE=s3 needs a store outside" eval 'grep -q "S3_ENDPOINT names one" <<<"$(upc UPLOAD_STORE=s3 || true)" && [ ! -e "$up" ]'
out=$(upc UPLOAD_STORE=s3 S3_ENDPOINT=https://s3.example.com S3_REGION=garage UPLOAD_S3_BUCKET=files UPLOAD_S3_KEY_FILE="$tmp/s3key")
check "  with one: the program over UPLOAD_DIR, no RustFS, the bucket and the key in their file alone" \
    eval 'grep -q "^COMPOSE_FILE=.*components/s3uploads/ejabberd-cluster.yaml" "$up/compose.env" && ! grep -q rustfs "$up/compose.env" && line "$up/s3/upload.env" S3_BUCKET=files && line "$up/s3/upload.env" S3_REGION=garage && [ "$(grep -rl t0psecret "$up")" = "$up/s3/upload.env" ] && ! grep -q t0psecret <<<"$out"'
check "  make show: the bucket outside" grep -q "^  UPLOAD_STORE *s3: new files go to the bucket files at https://s3.example.com;" <<<"$(mk show DOMAIN=upc.$D)"
cp "$up/s3/upload.env" "$tmp/s3env"; upc >/dev/null
check "  kept by the next make env" cmp -s "$up/s3/upload.env" "$tmp/s3env"
# a second host, made by itself: nothing in the program's settings is one host's alone
upc2() { mk env DOMAIN=upd.$D IP=192.0.2.9 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 UPLOAD_DIR="$tmp/updir" "$@"; }
s3out=(UPLOAD_STORE=s3 S3_ENDPOINT=https://s3.example.com S3_REGION=garage UPLOAD_S3_BUCKET=files UPLOAD_S3_KEY_FILE="$tmp/s3key")
upc2 "${s3out[@]}" >/dev/null
check "  two hosts of a cluster, each made by its own make env: the same settings for the program" eval 'diff <(sed s/upd/upc/ "$t/state/upd.$D/s3uploads/env") "$up/s3uploads/env" && cmp -s "$t/state/upd.$D/s3/upload.env" "$up/s3/upload.env"'
# what the uploads' directory says: an engine that answers LOOK for the program's look, OFF for its end and IN_USE for the shared directory's
cat > "$tmp/s3engine" <<EOF
#!/bin/sh
echo "\$*" >> "$tmp/s3asked"
case "\$*" in
    "volume inspect"*) exit 0 ;;
    ps*) exit 0 ;;
    *" look") [ -n "\$LOOK" ] && echo "\$LOOK"; exit ;;
    *" off") [ -z "\$OFF" ] || { echo "s3uploads: \$OFF" >&2; exit 1; }; exit 0 ;;
    *"--entrypoint test"*) exit \${IN_USE:-1} ;;
    *"--entrypoint grep"*) exit 0 ;;
esac
exec "$here/compat/engine" "\$@"
EOF
chmod +x "$tmp/s3engine"
: > "$t/x"      # (an unquoted ? of the shell's would be this file)
rc=0; out=$(ASKED=$tmp/s3engine LOOK= mk env DOMAIN=upq.$D IP=192.0.2.8 UPLOAD_STORE=s3) || rc=$?
check "UPLOAD_STORE=s3, the files there cannot be looked at, and a file x in the tree: taken, and it says how they are moved" \
    eval '[ $rc = 0 ] && grep -q "the files there are now stay on the disk; make uploads-to-s3" <<<"$out"'
rm "$t/x"
start() { (cd "$t" && DOMAIN=$1 ENGINE="$tmp/s3engine" scripts/up.sh 2>&1); }
for u in "up.ejabberd.$D" "upc.$D"; do      # one server, and a node of a cluster
    way() { local ASKED=$tmp/s3engine; if [ $u = "upc.$D" ]; then upc "$@"; else mk env DOMAIN=$u IP=192.0.2.8 "$@"; fi; }
    ups=$t/state/$u
    LOOK= way UPLOAD_STORE=s3 >/dev/null; start $u >/dev/null
    check "$u: make up notes that it ran with s3" [ -f "$ups/s3uploads/up" ]
    before=$(cat "$ups/compose.env"); : > "$tmp/s3asked"
    out=$(LOOK="3 100 2 1" way UPLOAD_STORE=local || true)
    check "  UPLOAD_STORE=local with two hollow files: refused, nothing written" eval 'grep -q "the content of 2 files is in the S3 store alone" <<<"$out" && [ "$(cat "$ups/compose.env")" = "$before" ]'
    if [ $u = "upc.$D" ]; then check "  it looked in the directory the nodes share" grep -q -- "-v $tmp/updir:/uploads .* look" "$tmp/s3asked"; fi
    out=$(LOOK="0 0 0 0" way UPLOAD_STORE=local || true)
    check "  a directory without a trace of the store, one not mounted: refused" eval 'grep -q "no trace of the store.*mounted" <<<"$out" && [ "$(cat "$ups/compose.env")" = "$before" ]'
    out=$(LOOK= way UPLOAD_STORE=local || true)
    check "  no look possible: refused" grep -q "cannot be seen" <<<"$out"
    LOOK="3 100 0 1" way UPLOAD_STORE=local >/dev/null
    check "  no hollow file: taken" eval '! grep -q "UPLOAD_STORE\|s3uploads" "$ups/compose.env"'
    rc=0; out=$(OFF="the content of 1 files is in the store alone" start $u) || rc=$?
    check "  one more went to the store before make up: it stops, and says the way back" eval '[ $rc != 0 ] && grep -q "make up: UPLOAD_STORE=local cannot be: the content of 1 files .*UPLOAD_STORE=s3 takes it back" <<<"$out" && [ -f "$ups/s3uploads/up" ]'
    rc=0; OFF= start $u >/dev/null || rc=$?
    check "  none did: make up goes on, and it is over" eval '[ $rc = 0 ] && [ ! -e "$ups/s3uploads/up" ]'
done
rc=0; out=$(IN_USE=0 start "upc.$D") || rc=$?
check "a node without s3 over a directory in use with it: make up stops" eval '[ $rc != 0 ] && grep -q "make up: .*nodes share is in use with UPLOAD_STORE=s3.*Nothing was started" <<<"$out"'
rc=0; out=$(IN_USE=125 start "upc.$D") || rc=$?
check "  and where that cannot be told" eval '[ $rc != 0 ] && grep -q "cannot be looked at" <<<"$out"'
mkdir "$tmp/updir/.s3uploads"
check "  make env refuses it too, for a host made new" eval 'grep -q "nodes share is in use with UPLOAD_STORE=s3" <<<"$(mk env DOMAIN=upe.$D IP=192.0.2.9 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.3 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 UPLOAD_DIR="$tmp/updir" || true)" && [ ! -e "$t/state/upe.$D" ]'
check "  and takes it with s3" eval 'mk env DOMAIN=upe.$D IP=192.0.2.9 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.3 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 UPLOAD_DIR="$tmp/updir" "${s3out[@]}" >/dev/null'
check "S3UPLOADS= is no setting" grep -q 'S3UPLOADS is no setting: UPLOAD_STORE is local or s3' <<<"$(upenv S3UPLOADS=1 || true)"

# PUSH_SERVICE, apushd or fpush, is push.<domain>, and WITH_PUSH=0 none; each one's files stay as they were while another is chosen
as=$t/state/as.$D fk=$tmp/fpush-keys
asenv() { mk env DOMAIN=as.$D IP=192.0.2.8 "$@"; }
asenv >/dev/null
check "the push service is apushd unless something else is chosen, and nothing is written of it" \
    eval '! grep -q "^PUSH\|no-apushd\|fpush" "$as/compose.env" && ! grep -q "APUSHD=" "$as/settings.env" && grep -q "^  PUSH_SERVICE *apushd: .*push.as.$D" <<<"$(mk show DOMAIN=as.$D)"'
(cd "$as/apushd" && sha256sum *) > "$tmp/apushd.sums"
check "and a push service there is not" grep -q "PUSH_SERVICE is apushd or fpush, not 'monal'" <<<"$(asenv PUSH_SERVICE=monal || true)"
check "APUSHD= is no setting" grep -q 'APUSHD and FPUSH are no settings: PUSH_SERVICE is' <<<"$(asenv APUSHD=0 || true)"
out=$(asenv WITH_PUSH=0)
check "WITH_PUSH=0: the compose file that leaves apushd out, the server told, apushd's keys and settings untouched" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose/no-apushd.yaml" "$as/compose.env" && line "$as/settings.env" APUSHD=0 && (cd "$as/apushd" && sha256sum --quiet -c "$tmp/apushd.sums") && grep -q "push: none here" <<<"$out"'
asenv >/dev/null
check "  kept by the next make env, as a line of its own" eval 'line "$as/settings.env" APUSHD=0 && line "$as/compose.env" WITH_PUSH=0'
check "  make show says it; make dns has no push" eval 'grep -q "^  WITH_PUSH *no: none here" <<<"$(mk show DOMAIN=as.$D)" && ! mk dns DOMAIN=as.$D IP=192.0.2.8 | grep "^push " >/dev/null'
check "PUSH_SERVICE=fpush without keys is refused, and names what is missing" grep -q 'PUSH_SERVICE=fpush needs your app.s keys: PUSH_FPUSH_KEYS=' <<<"$(asenv PUSH_SERVICE=fpush || true)"
mkdir -p "$fk"
check "  a directory without modules.json too" grep -q 'there is no modules.json in it' <<<"$(asenv PUSH_SERVICE=fpush PUSH_FPUSH_KEYS="$fk" || true)"
echo '{"app": {"type": "apple", "is_default_module": true, "apns": {"certFilePath": "/etc/fpush/app.p12", "certPassword": "t0psecret", "topic": "im.example"}}}' > "$fk/modules.json"
check "  a key file that is not there" grep -q 'modules.json names /etc/fpush/app.p12, and .* is not there' <<<"$(asenv PUSH_SERVICE=fpush PUSH_FPUSH_KEYS="$fk" || true)"
check "  nothing of fpush was written by then" eval '[ ! -e "$as/fpush" ] && line "$as/settings.env" APUSHD=0 && ! grep -q compose.fpush "$as/compose.env"'
echo not-a-key > "$fk/app.p12"
rc=0; out=$(asenv PUSH_SERVICE=fpush PUSH_FPUSH_KEYS="$fk") || rc=$?
own=$(sed -n 's/^EJABBERD_MACRO_PUSH_COMPONENT={[^:]*: {password: \([A-Za-z0-9]*\)}.*/\1/p' "$as/secrets.env")
check "PUSH_SERVICE=fpush: its compose file and image, the server told, and apushd left out and untouched" \
    eval '[ $rc = 0 ] && grep -q "^COMPOSE_FILE=.*:compose/no-apushd.yaml:compose/fpush.yaml" "$as/compose.env" && line "$as/compose.env" FPUSH_IMAGE=registry.example.org/im/fpush:9c69814 && line "$as/settings.env" APUSHD=0 && (cd "$as/apushd" && sha256sum --quiet -c "$tmp/apushd.sums")'
check "  its settings are JSON: push.<domain> with the secret there was, the server's name, the operator's block" \
    python3 -c 'import json, sys; s = json.load(open(sys.argv[1])); c = s["component"]; assert (c["componentHostname"], c["componentKey"], c["serverHostname"], c["serverPort"]) == ("push.as." + sys.argv[2], sys.argv[3], "ejabberd", 5347) and s["pushModules"]["app"]["apns"]["topic"] == "im.example"' "$as/fpush/settings.json" "$D" "$own"
check "  no secret and no key is printed" eval '! grep -q "t0psecret\|not-a-key\|$own" <<<"$out"'
check "  make show says it" grep -q "^  PUSH_SERVICE *fpush: .*push.as.$D" <<<"$(mk show DOMAIN=as.$D)"
rm -r "$fk"
check "  the next make env needs no keys and changes nothing" eval 'sha256sum "$as"/fpush/* > "$tmp/fpush.sums" && asenv >/dev/null && sha256sum --quiet -c "$tmp/fpush.sums"'
for none in none off ""; do
    asenv PUSH_SERVICE=fpush >/dev/null; asenv PUSH_SERVICE=$none >/dev/null
    check "  the old PUSH_SERVICE=$none on it: none" eval '! grep -q compose.fpush "$as/compose.env" && line "$as/settings.env" APUSHD=0'
done
out=$(asenv PUSH_SERVICE=apushd)
check "PUSH_SERVICE=apushd: it is there again with the same keys, and fpush's are kept" \
    eval 'grep -q "push: our own apushd, for this server.s accounts" <<<"$out" && ! grep -q "no-apushd\|fpush" "$as/compose.env" && ! grep -q "APUSHD=" "$as/settings.env" && (cd "$as/apushd" && sha256sum --quiet -c "$tmp/apushd.sums") && [ -s "$as/fpush/app.p12" ]'
check "push.<domain> has no record and no name in the certificate, with it or without" \
    eval '! mk dns DOMAIN=as.$D IP=192.0.2.8 | grep "^push \|_tcp.push " >/dev/null && ! (cd "$t" && DOMAIN=as.$D scripts/dns.sh certnames) | grep push >/dev/null'
# a deployment of 202612.1 whose apushd served other servers too: said, and stopped until it is told to go on
sed -i '/^PUSH_SERVICE=/d' "$as/compose.env"; printf 'PUSH_SERVICE=apushd-public\nPUBLIC_PUSH_DENY=spam.example.net\n' >> "$as/compose.env"
echo a-key > "$as/apushd/register-1.key"
before=$(cat "$as/compose.env" "$as/apushd/settings.json")
rc=0; out=$(asenv) || rc=$?; echo "      $out"
check "PUSH_SERVICE=apushd-public in the state: make env says that it is gone and what to say, and changes nothing" \
    eval '[ $rc != 0 ] && grep -q "PUSH_SERVICE=apushd-public is gone: phones with accounts on other servers get no push from here any more. .*apushd#other-servers. Say PUSH_SERVICE=apushd to go on" <<<"$out" && [ "$(cat "$as/compose.env" "$as/apushd/settings.json")" = "$before" ]'
check "  given, the same" grep -q 'PUSH_SERVICE=apushd-public is gone' <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 PUSH_SERVICE=apushd-public || true)"
check "  make up stops too, before compose" eval 'grep -q "PUSH_SERVICE=apushd-public is gone.*Nothing was stopped" <<<"$(mk up DOMAIN=as.$D COMPOSE="echo compose-would-run" || true)"'
asenv PUSH_SERVICE=apushd >/dev/null
check "  told to go on: apushd for this server alone, the signing key where it was, and nothing more to say" \
    eval 'line "$as/compose.env" PUSH_SERVICE=apushd && ! grep -q PUBLIC_PUSH "$as/compose.env" && ! grep -q "\"public\"" "$as/apushd/settings.json" && [ "$(cat "$as/apushd/register-1.key")" = a-key ] && ! grep -q "is gone" <<<"$(asenv)"'
rm "$as/apushd/register-1.key"; asenv WITH_PUSH=0 >/dev/null
for s in prosody openfire; do
    mk env DOMAIN=as-$s.$D IP=192.0.2.8 SERVER=$s WITH_PUSH=0 >/dev/null || true
    check "WITH_PUSH=0 with SERVER=$s: none, the server told" eval 'line "$t/state/as-$s.$D/settings.env" APUSHD=0 && line "$t/state/as-$s.$D/compose.env" WITH_PUSH=0 && grep -q compose/no-apushd.yaml "$t/state/as-$s.$D/compose.env"'
done
# the reserved names: one list for the servers, and a deployment's own
want=$(grep -v '^#' "$root/reserved-names" | xargs)
check "ejabberd.yml's RESERVED_NAMES is the file reserved-names, name for name" \
    eval '[ "$(sed -n "/^  RESERVED_NAMES: \[/,/\]/p" "$root/ejabberd/ejabberd.yml" | sed "s/RESERVED_NAMES://" | tr -d "[]\"," | xargs)" = "$want" ]'
check "and so is prosody.cfg.lua's list" \
    eval '[ "$(sed -n "/ENV_RESERVED_NAMES or \[\[/,/\]\]/p" "$root/prosody/prosody.cfg.lua" | sed "1d; s/\]\].*//" | xargs)" = "$want" ]'
check "a deployment without a list of its own has no line about them" \
    eval '! grep -q RESERVED "$t/state/plain.$D/settings.env"'
printf '%s\n' '# ours' admin root 'front.desk  # the shop' > "$t/state/plain.$D/reserved-names"
mk env DOMAIN=plain.$D IP=192.0.2.8 >/dev/null
check "with state/<domain>/reserved-names, ejabberd's macro is that list" \
    line "$t/state/plain.$D/settings.env" 'EJABBERD_MACRO_RESERVED_NAMES=["admin", "root", "front.desk"]'
up() { mk up COMPOSE="echo compose-would-run" "$@" || true; }
mk env DOMAIN=plain.$D IP=192.0.2.8 IMAGE=registry.example.org/im/older:1 >/dev/null
check "and make up does not start an image that does not know the setting" \
    grep -q 'make up: RESERVED_NAMES=.* is set, and the image registry.example.org/im/older:1 does not know that setting' <<<"$(up DOMAIN=plain.$D)"
printf '%s\n' root postmaster > "$t/state/plain.$D/reserved-names"
check "a list without admin is refused with ejabberd, whose administrator is that name" \
    grep -q 'reserved-names does not reserve admin' <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 || true)"
printf '%s\n' admin Root > "$t/state/plain.$D/reserved-names"
check "a name that is none is refused" grep -q "'Root' is no name to reserve" <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 || true)"
: > "$t/state/plain.$D/reserved-names"
check "and an empty list" grep -q 'reserved-names names nobody' <<<"$(mk env DOMAIN=plain.$D IP=192.0.2.8 || true)"
mk env DOMAIN=rp.$D IP=192.0.2.8 SERVER=prosody >/dev/null
check "SERVER=prosody: no line without the file" eval '! grep -q RESERVED "$t/state/rp.$D/settings.env"'
printf '%s\n' root front.desk > "$t/state/rp.$D/reserved-names"
mk env DOMAIN=rp.$D IP=192.0.2.8 SERVER=prosody >/dev/null
check "with it, RESERVED_NAMES is that list (no admin by name there)" line "$t/state/rp.$D/settings.env" 'RESERVED_NAMES=root front.desk'
check "Openfire's anonymous logins are off at every start: the plugin turns them on once its fence is up" \
    eval 'grep -qx "xmpp.auth.anonymous = false" "$root/openfire/openfire.properties" && grep -qxF "plugin.anotherim.guests.on = \${GUESTS}" "$root/openfire/openfire.properties"'
check "the Openfire plugin's list is the file itself" cmp -s "$root/reserved-names" "$root/openfire/modules/anotherim/src/main/resources/reserved-names"
check "the proof of work's web page runs the same script on Openfire as on ejabberd" \
    cmp -s <(sed -n '/^+pow_script() ->/,/^+    >>\./s/^+      "\(.*\)\\n"$/\1/p' "$root/ejabberd/patches/ejabberd/06-captcha-pow-web.patch") "$root/openfire/modules/anotherim/src/main/resources/captcha/pow.js"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire >/dev/null
# a part that asks the server about everybody's passwords from one address (signs_in=): Openfire's limit on failed logins leaves it alone
check "SERVER=openfire: SIGN_IN_HOSTS is not there without such a part" eval '! grep -q SIGN_IN_HOSTS "$t/state/ro.$D/settings.env"'
mkdir "$t/components/asker"; printf '%s\n' 'title=a part that signs people in' switch=ASKER signs_in=asker-check compose_openfire=components/asker/compose.yaml > "$t/components/asker/component"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire ASKER=1 >/dev/null
check "and with one it names its service" line "$t/state/ro.$D/settings.env" SIGN_IN_HOSTS=asker-check.
check "make up stops at an image that does not know it" grep -q 'make up: SIGN_IN_HOSTS=asker-check. is set, and the image .* does not know that setting' <<<"$(mk up COMPOSE="echo compose-would-run" DOMAIN=ro.$D || true)"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire ASKER=0 >/dev/null; rm -r "$t/components/asker"
check "SERVER=openfire: no line without the file" eval '! grep -q RESERVED "$t/state/ro.$D/settings.env"'
printf '%s\n' root front.desk > "$t/state/ro.$D/reserved-names"
mk env DOMAIN=ro.$D IP=192.0.2.8 SERVER=openfire >/dev/null
check "with it, RESERVED_NAMES is that list" line "$t/state/ro.$D/settings.env" 'RESERVED_NAMES=root front.desk'
# a cluster: what runs once (a component with a secret) runs on the hosts
# that say so; the settings of the server are the same on all
cl=(ENABLE_CLUSTER=1 SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" IP=192.0.2.8 BRIDGE_TEST=1)
mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODE=10.0.0.1 WITH_MUX=yes ENABLE_GUESTS=1 BRIDGE=1 IMAGE=registry.example.org/im/knows:1 >/dev/null
c1=$t/state/c1.$D
check "ENABLE_CLUSTER=1: the parts run on the first host" \
    line "$c1/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/cluster.yaml:compose/mux.yaml:compose/mux-cluster.yaml:components/bridge/cluster.yaml:state/c1.$D/compose.nodes.yaml
check "with their cluster files, and one address of the nodes, its own, CLUSTER_NODES not given" \
    eval 'line "$c1/compose.env" CLUSTER_NODES=10.0.0.1 && [ "$(grep -c "nodes:" "$c1/compose.nodes.yaml")" = 2 ]'
mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODES="10.0.0.1 10.0.0.2,10.0.0.3" >/dev/null
check "CLUSTER_NODES: each part is given the address of every node" \
    eval 'line "$c1/compose.env" "CLUSTER_NODES=10.0.0.1 10.0.0.2 10.0.0.3" && [ "$(grep -A4 "^  mux:" "$c1/compose.nodes.yaml" | xargs)" = "mux: extra_hosts: - nodes:10.0.0.1 - nodes:10.0.0.2 - nodes:10.0.0.3" ] &&
          grep -q "^  bridge:" "$c1/compose.nodes.yaml"'
check "CLUSTER_NODES without this CLUSTER_NODE, or with what is no address, is refused" \
    eval 'grep -q "leaves out this host.s CLUSTER_NODE, 10.0.0.1" <<<"$(mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODES=10.0.0.2 || true)" &&
          grep -q ".node2. is none" <<<"$(mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODES="10.0.0.1 node2" || true)"'
cp "$c1/settings.env" "$tmp/settings.first"; cp "$c1/secrets.env" "$tmp/secrets.first"
out=$(mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1)
check "another host, that state copied and CLUSTER_SEED given: none of their services, and it says so" \
    eval 'line "$c1/compose.env" COMPOSE_FILE=compose.yaml:compose/ejabberd.yaml:compose/cluster.yaml && line "$c1/compose.env" ENABLE_CLUSTER_PARTS=0 && grep -q "make env: .*not run on this host" <<<"$out"'
check "the server's settings and the parts' secrets are the first host's, but for CLUSTER_NODE and CLUSTER_SEED" \
    eval 'cmp -s <(grep -v "^NODE=\|^SEED=" "$c1/settings.env") <(grep -v "^NODE=\|^SEED=" "$tmp/settings.first") &&
          cmp -s "$c1/secrets.env" "$tmp/secrets.first" && grep -q "AUTH_METHOD=\[sql, anonymous\]" "$c1/settings.env"'
mk env DOMAIN=c1.$D "${cl[@]}" >/dev/null
check "a second make env there: the same, the guests' logins too" \
    eval 'line "$c1/compose.env" "PARTS_ELSEWHERE=mux bridge" && grep -q "AUTH_METHOD=\[sql, anonymous\]" "$c1/settings.env"'
check "make show says where they run" grep -q 'run on another host (ENABLE_CLUSTER_PARTS=no)' <<<"$(mk show DOMAIN=c1.$D)"
check "make up there stops what it still ran of them; the first host's does not" \
    eval 'grep -q " up -d --remove-orphans$" <<<"$(mk up DOMAIN=c1.$D COMPOSE="echo compose-would-run")" &&
          ! grep -q remove-orphans <<<"$(mk up DOMAIN=plain.$D COMPOSE="echo compose-would-run")"'
mk env DOMAIN=c1.$D "${cl[@]}" ENABLE_CLUSTER_PARTS=1 >/dev/null
mk env DOMAIN=c1.$D "${cl[@]}" >/dev/null
check "ENABLE_CLUSTER_PARTS=1 moves them there, and the next make env keeps it" \
    eval 'grep -q "^COMPOSE_FILE=.*:compose/mux.yaml:compose/mux-cluster.yaml:" "$c1/compose.env" && line "$c1/compose.env" ENABLE_CLUSTER_PARTS=1'
mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODE=10.0.0.3 >/dev/null
check "that state copied to a third host: not there" line "$c1/compose.env" ENABLE_CLUSTER_PARTS=0
mk env DOMAIN=c1.$D "${cl[@]}" CLUSTER_NODE=10.0.0.1 CLUSTER_SEED=10.0.0.2 >/dev/null
check "the first host made anew with CLUSTER_SEED: it joins, and runs them only when told" \
    eval 'line "$c1/settings.env" SEED=10.0.0.2 && line "$c1/compose.env" ENABLE_CLUSTER_PARTS=0'
check "WITH_MUX=yes with rooms on a further domain is refused in a cluster, and taken with the first domain's alone" \
    eval 'out=$(mk env DOMAIN=c3.$D "${cl[@]}" CLUSTER_NODE=10.0.0.1 WITH_MUX=yes DOMAINS=c3.$D,d.$D || true); grep -q "is not built yet: ROOMS_DOMAINS=c3.$D" <<<"$out" && [ ! -e "$t/state/c3.$D" ] &&
          mk env DOMAIN=c3.$D "${cl[@]}" CLUSTER_NODE=10.0.0.1 WITH_MUX=yes DOMAINS=c3.$D,d.$D ROOMS_DOMAINS=c3.$D >/dev/null && grep -q "compose/mux-cluster.yaml" "$t/state/c3.$D/compose.env"'
# make forget: the lost node is taken out by a running one, never a running one or this host's own
fake=$tmp/compose
cat > "$fake" <<'EOF'
#!/bin/sh
case "$*" in *list_cluster) printf "'ejabberd@10.0.0.1'\\n'ejabberd@10.0.0.2'\\n" ;; *) echo "ran: $*" ;; esac
EOF
chmod +x "$fake"
forget() { mk forget DOMAIN=c1.$D COMPOSE="$fake" "$@" || true; }
check "make forget CLUSTER_NODE= of a lost node: ejabberdctl leave_cluster on this host's node" \
    grep -q "^ran: .*exec -T ejabberd ejabberdctl leave_cluster ejabberd@10.0.0.3$" <<<"$(forget CLUSTER_NODE=10.0.0.3)"
check "of one that runs: refused" eval 'out=$(forget CLUSTER_NODE=10.0.0.2); grep -q "ejabberd@10.0.0.2 runs" <<<"$out" && ! grep -q "^ran: .*leave_cluster" <<<"$out"'
check "of this host's own: refused" eval 'out=$(forget CLUSTER_NODE=10.0.0.1); grep -q "own node" <<<"$out" && ! grep -q "^ran: .*leave_cluster" <<<"$out"'
check "ENABLE_CLUSTER_PARTS=0 without ENABLE_CLUSTER=1 is refused" \
    grep -q 'ENABLE_CLUSTER_PARTS is for ENABLE_CLUSTER=yes' <<<"$(mk env DOMAIN=c2.$D IP=192.0.2.8 ENABLE_CLUSTER_PARTS=0 || true)"
# make setup (setup.sh) up to where a server is needed; the rest is tests/setup.sh's, live
sx=$t/state/sx.$D
setup() {   # setup SETTING...: its output and status in $out, $rc, no terminal about it
    rc=0; out=$(setsid -w env DNSQ="$tmp/dnsq" make -C "$t" --no-print-directory -s setup ENGINE="$here/compat/engine" REGISTRY=registry.example.org/im COMPOSE="echo compose-would-run" \
        DOMAIN=sx.$D IP=192.0.2.8 UP_WAIT=0 IMAGE=registry.example.org/im/knows:2 "$@" 2>&1 </dev/null) || rc=$?
}
printf '#!/bin/sh\nawk -v t="$1" -v n="$2" '"'"'$1 == t && $2 == n { $1 = $2 = ""; sub(/^  /, ""); print }'"'"' "%s"\n' "$tmp/records" > "$tmp/dnsq"; chmod +x "$tmp/dnsq"
echo "NS $D ns.$D." > "$tmp/records"; echo "SOA sx.$D x" >> "$tmp/records"
setup; check "make setup without a terminal and without ADMIN_PASSWORD is refused, and writes nothing" eval '[ $rc != 0 ] && grep -q "no terminal here" <<<"$out" && [ ! -e "$sx" ]'
for w in ADMIN_USERNAME=ann@other.example ADMIN_USERNAME=Ann ADMIN_USERNAME=a/b ENABLE_FEDERATION=may_be SERVER_MODE=matrix; do
    setup ADMIN_PASSWORD=pw-typed "$w"; check "make setup $w: refused in words, and writes nothing" eval '[ $rc != 0 ] && grep -q "make \(setup\|env\): .*${w%%=*}" <<<"$out" && [ ! -e "$sx" ]'
done
setup ADMIN_PASSWORD=pw-typed ADMIN_USERNAME=ann@sx.$D ENABLE_FEDERATION=no
check "make setup stops where the DNS records and the certificate are not there, says what to do, and starts nothing" \
    eval '[ $rc != 0 ] && grep -q "^@ .*IN A .*192.0.2.8" <<<"$out" && grep -q "Enter them at your DNS provider" <<<"$out" && grep -q "certs-selfsigned" <<<"$out" && ! grep -q compose-would-run <<<"$out"'
check "  ann@<the domain> is ann, kept for the server; the choices are taken" eval 'line "$sx/settings.env" EJABBERD_MACRO_ADMIN_NAME=ann && line "$sx/compose.env" ENABLE_FEDERATION=0 && line "$sx/setup" going'
zone_records() { awk -v d=sx.$D '$2 == "IN" { n = $1 == "@" ? d : $1 "." d; t = $3; sub(/^[^ ]+ +IN +[A-Z]+ +/, ""); print t, n, $0 }' "$sx/dns.zone" >> "$tmp/records"; }
zone_records
mk certs-selfsigned DOMAIN=sx.$D >/dev/null
setup ADMIN_PASSWORD=pw-typed CAPTCHA_DIFFICULTY=7
check "the same command again goes on: the records are there, make up runs, and the server is waited for" \
    eval '[ $rc != 0 ] && grep -q "records and the certificate are there" <<<"$out" && grep -q "compose-would-run.* up -d" <<<"$out" && line "$sx/settings.env" CAPTCHA_DIFFICULTY=7 && line "$sx/setup" admin=ann'
check "  the administrator's password is in nothing it wrote or said" eval '! grep -rq pw-typed "$sx" && ! grep -q pw-typed <<<"$out" && grep -rq "admin=ann" "$sx"'
mk env DOMAIN=sx.$D IP=192.0.2.8 >/dev/null; check "a make env keeps the administrator's name" line "$sx/settings.env" EJABBERD_MACRO_ADMIN_NAME=ann
cp "$tmp/records" "$tmp/records.all"; echo "SOA sx.$D x" > "$tmp/records"
setup ADMIN_PASSWORD=pw-typed
check "without the records it names DNS_CHECK=0" eval '[ $rc != 0 ] && grep -q "same command with DNS_CHECK=no" <<<"$out"'
setup ADMIN_PASSWORD=pw-typed DNS_CHECK=0
check "  and with it goes on, says so, and keeps no word of it" eval 'grep -q "goes on without them" <<<"$out" && grep -q "compose-would-run.* up -d" <<<"$out" && ! grep -rq DNS_CHECK "$sx"'
mv "$sx/certs" "$tmp/certs.away"; mkdir "$sx/certs"; setup ADMIN_PASSWORD=pw-typed DNS_CHECK=0
check "  but not without the certificate" eval '[ $rc != 0 ] && grep -q "the certificate: put" <<<"$out" && ! grep -q compose-would-run <<<"$out"'
rmdir "$sx/certs"; mv "$tmp/certs.away" "$sx/certs"; mv "$tmp/records.all" "$tmp/records"
sed -i 's/^going$/done/' "$sx/setup"
before=$(cd "$sx" && find . -type f | sort | xargs cat | cksum)
setup ADMIN_PASSWORD=pw-typed; check "after its end a second make setup is refused, names make env and make up, and changes nothing" \
    eval '[ $rc != 0 ] && grep -q "is set up already.*make env DOMAIN=.*make up DOMAIN=" <<<"$out" && [ "$(cd "$sx" && find . -type f | sort | xargs cat | cksum)" = "$before" ]'
rm "$sx/setup"; before=$(cd "$sx" && find . -type f | sort | xargs cat | cksum)
setup ADMIN_PASSWORD=pw-typed; check "so is one on a deployment it has not made" eval '[ $rc != 0 ] && grep -q "is there already" <<<"$out" && [ "$(cd "$sx" && find . -type f | sort | xargs cat | cksum)" = "$before" ]'
SETUP_ADMIN=ann mk env DOMAIN=sp.$D IP=192.0.2.8 SERVER=openfire >/dev/null; mk env DOMAIN=sp.$D IP=192.0.2.8 >/dev/null
check "Openfire of make setup: the administrator's name is reserved beside the default list, also after a make env, and no password of his is in state/" \
    eval 'line "$t/state/sp.$D/settings.env" ADMIN_NAME=ann && grep -q "^RESERVED_NAMES=.* root .* ann$" "$t/state/sp.$D/settings.env" && line "$t/state/sp.$D/openfire.env" ADMIN_PASSWORD='
# a part's own names are looked at too, but not the part itself, which does not run yet
for w in WITH_WEB=1 WITH_NTFY=1 "WITH_MUX=yes ENABLE_GUESTS=1" "WITH_TELEGRAM=1 TELEGRAM_API_ID=1 TELEGRAM_API_HASH=x" "WITH_WEB=1 WITH_NTFY=1 WITH_MUX=yes"; do
    rm -rf -- "$sx"; echo "SOA sx.$D x" > "$tmp/records"
    setup ADMIN_PASSWORD=pw-typed $w; was=$rc
    zone_records; mk certs-selfsigned DOMAIN=sx.$D >/dev/null
    setup ADMIN_PASSWORD=pw-typed $w
    check "make setup with $w: past the records once they are there, to make up" \
        eval '[ $was != 0 ] && grep -q "records and the certificate are there" <<<"$out" && grep -q "compose-would-run.* up -d" <<<"$out"'
done
mk env DOMAIN=so.$D IP=192.0.2.8 SERVER=openfire >/dev/null; check "make env alone makes Openfire's account admin a password, as before" eval 'grep -q "^ADMIN_PASSWORD=." "$t/state/so.$D/openfire.env" && ! grep -q ADMIN_NAME "$t/state/so.$D/settings.env"'

# what is fixed once a deployment has started, and what stays free
fx=$t/state/fx.$D
K=IMAGE=registry.example.org/im/knows:2    # an image make up takes (it knows DOMAINS and the like)
fenv() { mk env DOMAIN=fx.$D IP=192.0.2.8 $K "$@" || true; }
start() { mk up COMPOSE="echo compose-would-run" DOMAIN=${1:-fx.$D} >/dev/null; }
snap() { (cd "$1" && find . -type f ! -name unstarted | sort | xargs cat | cksum; find . | sort | grep -v unstarted | cksum); }
mk env DOMAIN=fx.$D IP=192.0.2.8 DOMAINS="fx.$D b.$D c.$D" $K >/dev/null
check "a deployment not started yet is marked so" [ -f "$fx/unstarted" ]
mk env DOMAIN=fx.$D IP=192.0.2.8 DOMAINS=fx.$D,b.$D SQL_HOST=db1.example.org $K >/dev/null
check "before the first start everything may be changed: a domain taken out, another database" \
    eval 'line "$fx/compose.env" "DOMAINS=fx.$D,b.$D" && line "$fx/settings.env" EJABBERD_MACRO_SQL_HOST=db1.example.org && [ -f "$fx/unstarted" ]'
check "make show says that it has not started and all is still free" grep -q 'not started yet: every choice may still be changed' <<<"$(mk show DOMAIN=fx.$D)"
start
check "make up takes the mark away" [ ! -e "$fx/unstarted" ]
before=$(snap "$fx")
refused() {  # refused WHAT SETTING...: make env stops with the fixed choice's sentence, names what is left behind and the word, writes nothing
    local what=$1; shift
    out=$(fenv "$@")
    check "started: $* is refused, with what would be left behind and the way on; nothing written" \
        eval 'grep -q "is fixed once a deployment has started" <<<"$out" && grep -q "$what" <<<"$out" && grep -q "CONVERTED=yes" <<<"$out" && [ "$(snap "$fx")" = "$before" ]'
}
refused "the accounts" SERVER=prosody
refused "the rooms" WITH_MUX=yes
refused "the accounts, rosters, history and rooms are in the database" SQL_HOST=db2.example.org
refused "are in the database" SQL_HOST=postgres
refused "are in the database" SQL_PORT=5433
refused "are in the database" SQL_DATABASE=other
refused "the accounts and rooms of b.$D" DOMAINS=fx.$D
refused "the accounts and rooms of b.$D" DOMAINS="fx.$D c.$D"
refused "the uploads" ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 UPLOAD_DIR="$tmp"
echo "      $(fenv SQL_HOST=db2.example.org | head -1 | cut -c1-400)"
check "the refusal ends with the other way: a new start, which loses everything" grep -q 'not that word but a new start (docs/install.md: its volumes and state directory go, and everything with them)' <<<"$(fenv SQL_HOST=db2.example.org)"
check "a procedure that is not there yet is said plainly" grep -q 'there is no procedure for it yet' <<<"$(fenv SQL_HOST=db2.example.org)"
out=$(fenv WITH_TELEGRAM=1 ENABLE_FEDERATION=no DOMAINS="fx.$D, b.$D, d.$D" CAPTCHA_DIFFICULTY=7 UPLOAD_PORT=5446 IMAGE=registry.example.org/im/knows:3 TLS_CERTS=files SQL_POOL=20 SQL_USER=other)
check "started: what is free changes as ever: a part on, federation, a domain added, limits, a port, an image, the database's user" \
    eval 'grep -q ":compose/tackygram.yaml" "$fx/compose.env" && line "$fx/compose.env" ENABLE_FEDERATION=0 && line "$fx/compose.env" "DOMAINS=fx.$D,b.$D,d.$D" &&
          line "$fx/compose.env" IMAGE=registry.example.org/im/knows:3 && line "$fx/settings.env" CAPTCHA_DIFFICULTY=7 && ! grep -q "is fixed" <<<"$out" && [ ! -e "$fx/unstarted" ]'
fenv WITH_TELEGRAM=0 ENABLE_FEDERATION=yes FEDERATION_DOMAINS= WITH_PUSH=0 >/dev/null
check "  and back: the part off again, and no push service" eval '! grep -q compose/tackygram.yaml "$fx/compose.env" && line "$fx/compose.env" WITH_PUSH=0'
fenv SQL_HOST=db1.example.org SERVER=ejabberd WITH_MUX=no ENABLE_CLUSTER=0 DOMAINS="fx.$D d.$D b.$D" >/dev/null
check "a fixed choice given as it is, is no change" eval '! grep -q "is fixed" <<<"$(fenv SQL_HOST=db1.example.org SERVER=ejabberd WITH_MUX=no ENABLE_CLUSTER=0)"'
out=$(fenv SQL_HOST=db2.example.org CONVERTED=1)
check "CONVERTED=1, the one word for all: the operator moved the data, the choice is taken" line "$fx/settings.env" EJABBERD_MACRO_SQL_HOST=db2.example.org
fenv WITH_MUX=yes CONVERTED=1 >/dev/null
fenv ENABLE_FEDERATION=no PUSH_SERVICE=apushd >/dev/null; fenv ENABLE_FEDERATION=" " FEDERATION= >/dev/null
check "FEDERATION= given empty is not given: a closed server stays closed" line "$fx/compose.env" ENABLE_FEDERATION=0
fenv ENABLE_FEDERATION=yes FEDERATION_DOMAINS= >/dev/null
check "  and ENABLE_FEDERATION=yes FEDERATION_DOMAINS= opens it" eval '! grep -q "FEDERATION" "$fx/compose.env"'
check "the part's own fixed choice: a domain's rooms are not taken away (ROOMS_DOMAINS)" \
    grep -q "ROOMS_DOMAINS is fixed once a deployment has started.*the rooms of b.$D" <<<"$(fenv ROOMS_DOMAINS="fx.$D d.$D")"
out=$(mk show DOMAIN=fx.$D)
check "make show lists what is fixed, with its value, and what is free" \
    eval 'grep -q "fixed  *since the first start" <<<"$out" && grep -q "SERVER=ejabberd" <<<"$out" && grep -q "SQL_HOST=db2.example.org" <<<"$out" && grep -q "free  *.*the parts on and off" <<<"$out"'
check "make show without a deployment says which choices are fixed once started" grep -q 'fixed once the deployment has started: DOMAIN, SERVER, WITH_MUX' <<<"$(mk show)"
# a deployment made before there was a mark has started
mk env DOMAIN=fo.$D IP=192.0.2.8 >/dev/null; rm -f "$t/state/fo.$D/unstarted"
check "a deployment without the mark, as every one made before, counts as started" \
    grep -q 'SERVER is fixed once a deployment has started' <<<"$(mk env DOMAIN=fo.$D IP=192.0.2.8 SERVER=prosody || true)"
mk env DOMAIN=fc.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" $K >/dev/null; start fc.$D
check "the server's own fixed choice: the uploads' directory of a cluster" \
    grep -q 'UPLOAD_DIR is fixed once a deployment has started' <<<"$(mkdir -p "$tmp/u2"; mk env DOMAIN=fc.$D IP=192.0.2.8 UPLOAD_DIR="$tmp/u2" || true)"
mk env DOMAIN=fh.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 UPLOAD_DIR="$tmp" WITH_MUX=yes $K >/dev/null; start fh.$D
check "a started first host with the bundled database, its state copied to another host: SQL_HOST is the first's address there, and nothing is refused" \
    eval 'out=$(mk env DOMAIN=fh.$D IP=192.0.2.8 CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 || true); ! grep -q "is fixed" <<<"$out" && line "$t/state/fh.$D/settings.env" EJABBERD_MACRO_SQL_HOST=10.0.0.1 && line "$t/state/fh.$D/compose.env" ENABLE_CLUSTER_PARTS=0'
check "and on that host it is fixed again" grep -q 'SQL_HOST is fixed' <<<"$(mk env DOMAIN=fh.$D IP=192.0.2.8 SQL_HOST=10.0.0.9 || true)"
mk env DOMAIN=fj.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 UPLOAD_DIR="$tmp" $K >/dev/null; start fj.$D
before=$(snap "$t/state/fj.$D")
check "a first host's copied state given another CLUSTER_NODE and no CLUSTER_SEED would be a second first node: refused, nothing written" \
    eval 'grep -q "CLUSTER_NODE=10.0.0.2 is another host than the one this state was made for (10.0.0.1), and no CLUSTER_SEED" <<<"$(mk env DOMAIN=fj.$D IP=192.0.2.8 CLUSTER_NODE=10.0.0.2 SQL_HOST=10.0.0.1 || true)" && [ "$(snap "$t/state/fj.$D")" = "$before" ]'
check "  and it says what to do when it is this same host whose address changed" \
    grep -q "If it is this same host and its address changed: make down, empty its .database. volume" <<<"$(mk env DOMAIN=fj.$D IP=192.0.2.8 CLUSTER_NODE=10.0.0.2 SQL_HOST=10.0.0.1 || true)"
mk env DOMAIN=fk.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 UPLOAD_DIR="$tmp" $K >/dev/null; start fk.$D
check "  with CONVERTED=1 it is taken: the first host under its new address, still the one that runs the parts" \
    eval 'mk env DOMAIN=fk.$D IP=192.0.2.8 CLUSTER_NODE=10.0.0.2 CLUSTER_NODES="10.0.0.2 10.0.0.3" CONVERTED=1 >/dev/null; line "$t/state/fk.$D/compose.env" CLUSTER_NODE=10.0.0.2 && line "$t/state/fk.$D/compose.env" ENABLE_CLUSTER_PARTS=1 && line "$t/state/fk.$D/compose.env" "CLUSTER_NODES=10.0.0.2 10.0.0.3"'
check "  and another host is given the first one's new address with CONVERTED=1 (without it, refused)" \
    eval 'e() { mk env DOMAIN=fl.$D IP=192.0.2.8 SQL_HOST=10.0.0.9 CLUSTER_SEED=10.0.0.9 CLUSTER_NODES="10.0.0.9 10.0.0.3" "$@" || true; }
          mk env DOMAIN=fl.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.3 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 UPLOAD_DIR="$tmp" $K >/dev/null; start fl.$D
          grep -q "SQL_HOST is fixed" <<<"$(e)" && e CONVERTED=1 >/dev/null && line "$t/state/fl.$D/settings.env" EJABBERD_MACRO_SQL_HOST=10.0.0.9 && line "$t/state/fl.$D/settings.env" SEED=10.0.0.9 && line "$t/state/fl.$D/compose.env" ENABLE_CLUSTER_PARTS=0'
check "  with a PostgreSQL of one's own the first host joins the others under its new address, and ENABLE_CLUSTER_PARTS=1 keeps the parts there" \
    eval 'mk env DOMAIN=fm.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 SQL_HOST=10.0.0.50 UPLOAD_DIR="$tmp" $K >/dev/null; start fm.$D
          mk env DOMAIN=fm.$D IP=192.0.2.8 CLUSTER_NODE=10.0.0.9 CLUSTER_SEED=10.0.0.2 CLUSTER_NODES="10.0.0.9 10.0.0.2" ENABLE_CLUSTER_PARTS=1 >/dev/null; line "$t/state/fm.$D/compose.env" CLUSTER_NODE=10.0.0.9 && line "$t/state/fm.$D/compose.env" ENABLE_CLUSTER_PARTS=1'
check "another CLUSTER_NODE beside a database that is not the first host's is still refused" \
    grep -q 'SQL_HOST is fixed' <<<"$(mk env DOMAIN=fj.$D IP=192.0.2.8 CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.9 || true)"
# a cluster whose hosts lost each other: make status and make check say so and fail (cluster.sh, on ejabberdctl's list)
T=$(printf '\t')
whole="ejabberd@ejabberd1${T}true${T}The node ejabberd@ejabberd1 is started. Status: started
ejabberd 26.12 is running in that node${T}0${T}373${T}356${T}none
'ejabberd@10.0.0.2'${T}true${T}The node is started
ejabberd 26.12 is running in that node${T}0${T}1${T}1${T}none"
parted="ejabberd@ejabberd1${T}true${T}The node ejabberd@ejabberd1 is started. Status: started
ejabberd 26.12 is running in that node${T}0${T}373${T}356${T}none
ejabberd@ejabberd2${T}false${T}[]${T}-1${T}-1${T}-1${T}unknown
'ejabberd@10.0.0.3'${T}false${T}[]${T}-1${T}-1${T}-1${T}unknown"
check "a cluster whose node sees every node it knows running: ok, exit 0" \
    eval 'out=$(printf "%s\n" "$whole" | "$root/scripts/cluster.sh") && [ "$(grep -c "^ok " <<<"$out")" = 2 ] && grep -q "10.0.0.2 runs" <<<"$out"'
check "a known node that does not run: a WRONG line for each, naming it and both readings, exit 1" \
    eval 'rc=0; out=$(printf "%s\n" "$parted" | "$root/scripts/cluster.sh") || rc=$?; [ $rc = 1 ] && [ "$(grep -c "^WRONG " <<<"$out")" = 2 ] &&
          grep -q "the node ejabberd@10.0.0.3 is known .* it is stopped, or the hosts lost each other" <<<"$out"'
mk env DOMAIN=cs.$D IP=192.0.2.8 ENABLE_CLUSTER=1 CLUSTER_NODE=10.0.0.1 SQL_HOST=10.0.0.9 UPLOAD_DIR="$tmp" >/dev/null
printf '#!/bin/sh\ncase "$*" in *list_cluster_detailed*) cat "%s/parted" ;; *) echo "compose $*" ;; esac\n' "$tmp" > "$tmp/compose-stub"; chmod +x "$tmp/compose-stub"
printf '%s\n' "$parted" > "$tmp/parted"
check "make status on such a cluster ends with an error and the line" \
    eval 'rc=0; out=$(mk status DOMAIN=cs.$D COMPOSE="$tmp/compose-stub") || rc=$?; [ $rc != 0 ] && grep -q "^WRONG  the node ejabberd@ejabberd2" <<<"$out"'
printf '#!/bin/sh\n' > "$tmp/no-records"; chmod +x "$tmp/no-records"     # a resolver with no record: DNS is WRONG
check "make check too, and also when DNS is WRONG before it" \
    eval 'rc=0; out=$(DNSQ="$tmp/no-records" PROBE=false FETCH=true mk check DOMAIN=cs.$D IP=192.0.2.8 COMPOSE="$tmp/compose-stub") || rc=$?
          [ $rc != 0 ] && grep -q "^WRONG  A cs" <<<"$out" && [ "$(grep -c "^WRONG  the node" <<<"$out")" = 2 ]'
check "a node that does not answer (an empty list) is WRONG, not ok" \
    eval 'rc=0; out=$("$root/scripts/cluster.sh" </dev/null) || rc=$?; [ $rc = 1 ] && grep -q "^WRONG  this host.s node" <<<"$out"'
# a part that runs once and is there twice (once.sh). The node here answers what it is asked: of the names in the question
# those of $1 are held by two nodes
two() {
    printf '#!/bin/sh\nq=$(cat); a=; for n in %s; do case $q in *"<<\\"$n\\">>"*) a="$a$n ejabberd@a ejabberd@b;" ;; esac; done\n[ -n "$a" ] && echo "{ok, \\"$a\\"}" || echo "{ok, []}"\n' "$1" > "$tmp/node"
    chmod +x "$tmp/node"; rc=0; out=$("$root/scripts/once.sh" "$t/state/cs.$D" "$tmp/node") || rc=$?
}
check "a gateway that runs on two hosts is WRONG, by its name and with what to do; exit 1" \
    eval 'two "telegram.cs.$D mux.cs.$D"; [ $rc = 1 ] && [ "$(grep -c "^WRONG .*connected twice, at the nodes ejabberd@a ejabberd@b.*ENABLE_CLUSTER_PARTS=no" <<<"$out")" = 2 ]'
check "a whole cluster is ok: apushd, push.<domain>, is beside every node, and nobody asks for it" \
    eval 'two "push.cs.$D"; [ $rc = 0 ] && grep -q "^ok " <<<"$out" && grep -q "^EJABBERD_MACRO_PUSH_COMPONENT=" "$t/state/cs.$D/secrets.env"'
printf '#!/bin/sh\ncat >/dev/null; exit 1\n' > "$tmp/node"
check "a node that does not answer: said, and no error of its own" \
    eval 'out=$("$root/scripts/once.sh" "$t/state/cs.$D" "$tmp/node") && grep -q "cannot be seen" <<<"$out"'
# failed logins are limited (ejabberd.yml: mod_fail2ban), never for the loopback and the private ranges
check "ejabberd.yml limits failed logins: 20 an address, ten minutes, but for the access rule never_banned (the macro FAIL2BAN_EXEMPT)" \
    eval 'sed -n "/^  mod_fail2ban:/,/^  mod_host_meta:/p" "$root/ejabberd/ejabberd.yml" | tr -s " \n" " " | grep "mod_fail2ban: access: FAIL2BAN_EXEMPT c2s_max_auth_failures: 20 c2s_auth_ban_lifetime: 600 " >/dev/null && line "$root/ejabberd/ejabberd.yml" "  FAIL2BAN_EXEMPT: never_banned"'
check "in a cluster everybody is exempt (a balancer gives all clients one address), on a single server not" \
    eval 'line "$t/state/cs.$D/settings.env" EJABBERD_MACRO_FAIL2BAN_EXEMPT=all && ! grep -q FAIL2BAN_EXEMPT "$t/state/plain.$D/settings.env"'
check "in a cluster nodes that lost each other join again by themselves; ENABLE_CLUSTER_REUNITE=no turns that off, and stays; a single server has no such setting" \
    eval 'line "$t/state/cs.$D/settings.env" EJABBERD_MACRO_CLUSTER_REUNITE=true && mk env DOMAIN=cs.$D IP=192.0.2.8 ENABLE_CLUSTER_REUNITE=no >/dev/null && mk env DOMAIN=cs.$D IP=192.0.2.8 >/dev/null &&
          line "$t/state/cs.$D/settings.env" EJABBERD_MACRO_CLUSTER_REUNITE=false && ! grep -q REUNITE "$t/state/plain.$D/settings.env" &&
          grep -q "ENABLE_CLUSTER_REUNITE is for ENABLE_CLUSTER=yes" <<<"$(mk env DOMAIN=lone.$D IP=192.0.2.8 ENABLE_CLUSTER_REUNITE=no 2>&1 || true)"'
check "the addresses never banned are the loopback and the private ranges; an IPv4 client seen as ::ffff:a.b.c.d falls under its IPv4 range, a public one under none" \
    python3 -c '
import ipaddress, re, sys
t = open(sys.argv[1]).read()
nets = [ipaddress.ip_network(n) for n in re.findall(r"^      - (\S+)$", t[t.index("  private_addresses:"):t.index("## The administrator")], re.M)]
def exempt(a):      # as ejabberd matches: an IPv4 address in IPv6 dress against the IPv4 ranges
    a = ipaddress.ip_address(a); a = getattr(a, "ipv4_mapped", None) or a
    return any(a.version == n.version and a in n for n in nets)
assert len(nets) == 7, nets
for a in "127.0.0.1 ::1 10.89.0.5 ::ffff:10.89.0.5 172.20.1.1 192.168.1.9 ::ffff:192.168.1.9 100.64.3.3 fd00::5".split(): assert exempt(a), a
for a in "203.0.113.7 ::ffff:203.0.113.7 2001:db8::7 172.32.0.1 100.128.0.1 8.8.8.8".split(): assert not exempt(a), a
' "$root/ejabberd/ejabberd.yml"
# DOMAIN and IP are looked at before anything is made of them
for bad in ../x 'Chat.example.org' 'a..example.org' '.example.org' 'example.org.' 'a b.example.org'; do
    check "DOMAIN='$bad' is refused, and no directory is made for it" \
        eval 'grep -q "DOMAIN is a domain in small letters" <<<"$(mk env DOMAIN="$bad" IP=192.0.2.8 || true)" && [ ! -e "$t/state/$bad" ] && [ ! -e "$t/x" ]'
done
for bad in 192.0.2 192.0.2.8.9 2001:db8::7 chat.example.org 300.1.1.1; do
    check "IP=$bad is refused: the public IPv4 address" \
        eval 'grep -q "IP is the server.s public IPv4 address" <<<"$(mk env DOMAIN=ipbad.$D IP=$bad || true)" && [ ! -e "$t/state/ipbad.$D" ]'
done
# yes and no: one switch in every form, every switch in one
yn=$t/state/yn.$D/compose.env; ntfy() { grep -q "compose/ntfy.yaml" "$yn"; }
yn() { out=$(mk env DOMAIN=yn.$D IP=192.0.2.8 "$@" || true); }
yn WITH_NTFY=no
bad=; for v in yes YES Yes 1 on On + true ' yes '; do yn WITH_NTFY="$v"; ntfy || bad="$bad '$v'"; yn; ntfy || bad="$bad '$v'(not kept)"; yn WITH_NTFY=no; done
check "yes, 1, on, + and true, in any case, turn a switch on, and a make env without it keeps it$bad" [ -z "$bad" ]
bad=; for v in no NO No 0 off Off - false '' ' '; do yn WITH_NTFY=yes; yn WITH_NTFY="$v"; ! ntfy || bad="$bad '$v'"; yn; ! ntfy || bad="$bad '$v'(not kept)"; done
check "no, 0, off, -, false, nothing and a space turn it off, and it stays off$bad" [ -z "$bad" ]
yn WITH_NTFY=yes; WITH_NTFY= ENABLE_FEDERATION= NTFY= yn
check "one that stands empty in the environment is not given: it turns nothing off" eval 'ntfy && ! grep -q "FEDERATION=" "$yn"'
WITH_NTFY=no yn; check "one that has a value there is given" eval '! ntfy'
bad=; for v in maybe 2 yess 'yes no' '*'; do yn WITH_NTFY="$v"; grep -qF "WITH_NTFY is yes or no, not '$v'" <<<"$out" || bad="$bad '$v'"; done
check "anything else is refused, with yes and no$bad" eval '[ -z "$bad" ] && ! ntfy'
bad=; for v in yes 1 on; do yn ENABLE_CAPTCHA=no; yn ENABLE_CAPTCHA=$v; line "$t/state/yn.$D/settings.env" CAPTCHA_ENABLED=1 || bad="$bad $v"; done
for v in image; do yn ENABLE_CAPTCHA=no; yn CAPTCHA_TYPE=$v; line "$t/state/yn.$D/settings.env" CAPTCHA_ENABLED=image || bad="$bad $v"; done
yn CAPTCHA_TYPE=pow; line "$t/state/yn.$D/settings.env" CAPTCHA_ENABLED=1 || bad="$bad pow"
yn CAPTCHA_TYPE=image; yn ENABLE_CAPTCHA=no; yn ENABLE_CAPTCHA=yes; line "$t/state/yn.$D/settings.env" CAPTCHA_ENABLED=image || bad="$bad kept"
yn CAPTCHA_TYPE=picture; check "ENABLE_CAPTCHA and CAPTCHA_TYPE: a kind named turns it on, and is kept while it is off$bad" eval '[ -z "$bad" ] && grep -q "CAPTCHA_TYPE is pow (a proof of work) or image (a picture of characters), not .picture" <<<"$out"'
yn CAPTCHA_TYPE=pow
bad=; for v in no 0 off OFF -; do yn ENABLE_FEDERATION=yes; yn ENABLE_FEDERATION="$v"; line "$yn" ENABLE_FEDERATION=0 || bad="$bad '$v'"; done
for v in yes 1 on +; do yn ENABLE_FEDERATION=no; yn ENABLE_FEDERATION="$v"; ! grep -q "FEDERATION" "$yn" || bad="$bad '$v'"; done
yn ENABLE_FEDERATION=no; yn FEDERATION_DOMAINS="friend.example.org, other.example.org"
check "ENABLE_FEDERATION is yes or no; domains named turn it on$bad" eval '[ -z "$bad" ] && line "$yn" "FEDERATION_DOMAINS=friend.example.org other.example.org" && ! grep -q ENABLE_FEDERATION "$yn"'
yn ENABLE_FEDERATION=no; check "  off, the domains are kept, and nobody is let in" eval 'line "$yn" ENABLE_FEDERATION=0 && line "$yn" "FEDERATION_DOMAINS=friend.example.org other.example.org"'
yn ENABLE_FEDERATION=yes; check "  on again, it is with them" eval 'line "$yn" "FEDERATION_DOMAINS=friend.example.org other.example.org" && ! grep -q ENABLE_FEDERATION "$yn"'
yn FEDERATION_DOMAINS=; check "  FEDERATION_DOMAINS= is everybody again" eval '! grep -q FEDERATION "$yn"'
yn ENABLE_FEDERATION=no FEDERATION_DOMAINS=friend.example.org; check "  no and domains at once is refused" grep -q "one or the other" <<<"$out"
names=$(here=$t state=$t/state/yn.$D; . "$t/scripts/frame.sh"; yes_no_names | xargs)
bad=; for n in $names; do
    yn $n=perhaps; grep -q "$n is yes" <<<"$out" || bad="$bad $n"
    yn $n=Off; ! grep -q "$n is yes" <<<"$out" || bad="$bad $n=Off"
done
echo "      $names"
check "every one of them speaks yes and no ($(wc -w <<<"$names"))$bad" eval '[ -z "$bad" ] && [ "$(wc -w <<<"$names")" -ge 20 ]'
check "in the files 1 and 0 stand" eval 'line "$yn" ENABLE_CLUSTER=0 && line "$yn" ENABLE_SQL_TLS=0 && line "$t/state/yn.$D/settings.env" CAPTCHA_ENABLED=0 && ! grep -rqE "^[A-Z_]+=(yes|no)$" "$t/state/yn.$D"'
yn WEB_ENABLED=yes; check "WEB_ENABLED is WITH_WEB now" eval 'grep -q "compose/web.yaml" "$yn" && grep -q "WEB_ENABLED is WITH_WEB now" <<<"$out"'
yn WEB=1; yn WITH_WEB=no; check "  and no turns it off" eval '! grep -q "compose/web.yaml" "$yn"'
# an invitation: the server's link for an app, and with the web client the same behind the # of a web address
printf '#!/bin/sh\nprintf "%%s\\t\\n" "$LINK"\n' > "$tmp/said"; chmod +x "$tmp/said"      # (ejabberdctl's tab behind it)
inv() { LINK=$1 COMPOSE="$tmp/said" "$t/scripts/invite.sh" yn.$D; }
app='xmpp:yn.example.org?register;preauth=a-B_9' person='xmpp:ann@yn.example.org?register;preauth=a-B_9;ibr=y'
check "an invitation is one line, an app's link, without the web client" [ "$(inv "$app")" = "$app" ]
mk env DOMAIN=yn.$D IP=192.0.2.8 WITH_WEB=yes >/dev/null
check "and with it a second one for a browser, the token behind the #" \
    [ "$(inv "$app")" = "$app"$'\n'"https://web.yn.$D/i/#xmpp%3Ayn.example.org%3Fregister%3Bpreauth%3Da-B_9" ]
check "  the same for one that names a person" \
    [ "$(inv "$person" | tail -1)" = "https://web.yn.$D/i/#xmpp%3Aann%40yn.example.org%3Fregister%3Bpreauth%3Da-B_9%3Bibr%3Dy" ]
check "  which a browser reads back as it was" [ "$(inv "$person" | tail -1 | python3 -c 'import sys, urllib.parse; print(urllib.parse.unquote(sys.stdin.read().split("#", 1)[1]), end="")')" = "$person" ]
# the quotas: none on a new deployment, 1G and 128M on one from before that never named them, and what was named stays
for s in ejabberd prosody openfire; do
    d=qu-$s.$D e=$t/state/qu-$s.$D/settings.env; q() { sed -n "s/^\(EJABBERD_MACRO_\)*$1=//p" "$e"; }
    mk env DOMAIN=$d IP=192.0.2.8 SERVER=$s >/dev/null
    check "quotas, $s: a new deployment has none, and make show says so" \
        eval '[ "$(q UPLOAD_QUOTA) $(q MESSAGE_QUOTA)" = "unlimited unlimited" ] && grep -q "QUOTA_FILES *unlimited an account; QUOTA_MESSAGES: unlimited" <<<"$(mk show DOMAIN=$d)"'
    mk env DOMAIN=$d IP=192.0.2.8 >/dev/null
    check "... and the next make env gives it none" [ "$(q UPLOAD_QUOTA) $(q MESSAGE_QUOTA)" = "unlimited unlimited" ]
    sed -i '/_QUOTA=/d' "$e"      # as 202612.2 wrote one that nobody named
    check "... one from 202612.2 is shown with that release's" grep -q "QUOTA_FILES *1G an account; QUOTA_MESSAGES: 128M" <<<"$(mk show DOMAIN=$d)"
    out=$(mk env DOMAIN=$d IP=192.0.2.8); mk env DOMAIN=$d IP=192.0.2.8 >/dev/null
    # (Openfire's number of messages may have been changed in its console: no line, and nothing is said over it)
    check "... and keeps them: written out, no word of anything deleted" \
        eval '[ "$(q UPLOAD_QUOTA) $(q MESSAGE_QUOTA)" = "1073741824 $([ $s = openfire ] || echo 134217728)" ] && ! grep -q LOSES <<<"$out"'
    mk env DOMAIN=$d IP=192.0.2.8 QUOTA_FILES=5G QUOTA_MESSAGES=unlimited >/dev/null; mk env DOMAIN=$d IP=192.0.2.8 >/dev/null
    check "... what is named stays" [ "$(q UPLOAD_QUOTA) $(q MESSAGE_QUOTA)" = "5368709120 unlimited" ]
done
# the server's image: named by the release's tag, never :latest; kept until another is given
for s in ejabberd prosody openfire; do
    n=anotherim-server$([ $s = ejabberd ] || echo -$s)
    mk env DOMAIN=im-$s.$D IP=192.0.2.8 SERVER=$s >/dev/null
    check "a new deployment with SERVER=$s names the server's image by this tree's version, not :latest" \
        eval 'grep -qE "^IMAGE=registry.example.org/im/$n:(dev|[0-9]{6}\.[0-9]+.*|[0-9]{4}\.[0-9]{2}-[0-9]+.*)$" "$t/state/im-$s.$D/compose.env" && ! grep -q "^IMAGE=.*:latest" "$t/state/im-$s.$D/compose.env"'
done
# the version by git's tags: 2026.12-3 after 202612.2, the tag itself at a release, and only that is published
g=$t/tags; mkdir -p "$g/scripts"; cp "$root/Makefile" "$g/"; cp "$root/scripts/tools.sh" "$g/scripts/"
gt() { git -C "$g" -c user.name=t -c user.email=t@example.org -c commit.gpgsign=false -c tag.gpgsign=false "$@" >/dev/null 2>&1; }
version() { ( unset VERSION IMAGE; make -s --no-print-directory -C "$g" --eval 'version-is: ; @echo "$(VERSION)"' version-is ) 2>/dev/null; }
publishes() { ( unset VERSION IMAGE; make -s --no-print-directory -C "$g" publish ENGINE=echo REGISTRY=registry.example.org/im "$@" ) 2>&1; }
gt init; gt add Makefile; gt commit -m one; gt tag 202612.2; gt commit --allow-empty -m two
check "after the tag 202612.2 the tree's version is that, with what git adds" grep -qE '^202612\.2-1-g[0-9a-f]+$' <<<"$(version)"
check "which make publish does not publish" grep -q "not at a release tag" <<<"$(publishes || true)"
gt tag 2026.12-3
check "at the tag 2026.12-3 the version is that tag" [ "$(version)" = 2026.12-3 ]
check "and make publish publishes it under that name alone" [ "$(publishes)" = "push registry.example.org/im/anotherim-server:2026.12-3" ]
gt commit --allow-empty -m three
check "a commit later it is that tag with what git adds, and not published" \
    eval 'grep -qE "^2026\.12-3-1-g[0-9a-f]+$" <<<"$(version)" && grep -q "not at a release tag" <<<"$(publishes || true)"'
gt tag 2026.12-32
check "2026.12-32 is a release too; 2026.13-1, 2026.12-0, 2026.12-300, 202612.3 and latest are none" \
    eval '[ "$(publishes)" = "push registry.example.org/im/anotherim-server:2026.12-32" ] && ( for v in 2026.13-1 2026.12-0 2026.12-300 202612.3 latest ""; do grep -q "not at a release tag" <<<"$(publishes VERSION="$v" || true)" || exit 1; done )'
gt commit --allow-empty -m four; gt tag 2027.1
check "at the tag 2027.1 the version is that tag, and make publish publishes it" \
    eval '[ "$(version)" = 2027.1 ] && [ "$(publishes)" = "push registry.example.org/im/anotherim-server:2027.1" ]'
gt commit --allow-empty -m five
check "a commit later it is 2027.1 with what git adds; 2027.0, 2027.100 and 2027.1-1 are no release" \
    eval 'grep -qE "^2027\.1-1-g[0-9a-f]+$" <<<"$(version)" && ( for v in 2027.0 2027.100 2027.1-1; do grep -q "not at a release tag" <<<"$(publishes VERSION="$v" || true)" || exit 1; done )'
mk env DOMAIN=im-ejabberd.$D IP=192.0.2.8 IMAGE=registry.example.org/im/anotherim-server:20261224.1 >/dev/null
mk env DOMAIN=im-ejabberd.$D IP=192.0.2.8 >/dev/null
check "a deployment keeps the image it names until another is given" line "$t/state/im-ejabberd.$D/compose.env" IMAGE=registry.example.org/im/anotherim-server:20261224.1
out=$(mk env DOMAIN=im-ejabberd.$D IP=192.0.2.8)
check "and make env from a tree of another release says so in a line, with the way to update" \
    grep -q "make env: this tree is registry.example.org/im/anotherim-server:.*, the deployment runs registry.example.org/im/anotherim-server:20261224.1: make env DOMAIN=im-ejabberd.$D IP=... IMAGE=.* and make up DOMAIN=im-ejabberd.$D update it" <<<"$out"
check "make show says the same" grep -q "this tree is .*, the deployment runs registry.example.org/im/anotherim-server:20261224.1: make env" <<<"$(mk show DOMAIN=im-ejabberd.$D)"
# the parts' images and apushd's the same way: kept as named, and said when this tree would take another
mk env DOMAIN=old.$D IP=192.0.2.8 WITH_MUX=yes WITH_TELEGRAM=1 MUX_IMAGE=registry.example.org/im/mux:0.2 TACKYGRAM_IMAGE=registry.example.org/im/tackygram:0.6.4 APUSHD_IMAGE=registry.example.org/im/apushd:0.5.2 >/dev/null
out=$(mk env DOMAIN=old.$D IP=192.0.2.8)
check "a deployment keeps the images of MUX, the Telegram gateway and apushd that it names" \
    eval 'line "$t/state/old.$D/compose.env" MUX_IMAGE=registry.example.org/im/mux:0.2 && line "$t/state/old.$D/compose.env" TACKYGRAM_IMAGE=registry.example.org/im/tackygram:0.6.4 && line "$t/state/old.$D/compose.env" APUSHD_IMAGE=registry.example.org/im/apushd:0.5.2'
check "and make env says for each which image this tree would take, with the way to it (a newer one may be a security release)" \
    eval 'grep -q "the group rooms (MUX): the deployment runs registry.example.org/im/mux:0.2, this tree would take registry.example.org/im/mux:0.4: make env DOMAIN=old.$D IP=... MUX_IMAGE=registry.example.org/im/mux:0.4 and make up DOMAIN=old.$D update it" <<<"$out" &&
          grep -q "the Telegram gateway: the deployment runs registry.example.org/im/tackygram:0.6.4, this tree would take registry.example.org/im/tackygram:0.7" <<<"$out" &&
          grep -q "apushd: the deployment runs registry.example.org/im/apushd:0.5.2, this tree would take registry.example.org/im/apushd:0.6" <<<"$out"'
check "make show says the same three" eval 'out=$(mk show DOMAIN=old.$D); [ "$(grep -c "the deployment runs .*, this tree would take" <<<"$out")" = 3 ]'
mk env DOMAIN=old.$D IP=192.0.2.8 MUX_IMAGE=registry.example.org/im/mux:0.4 >/dev/null
check "given the tree's image, the line for it is gone" eval '! grep -q "mux:0.2" <<<"$(mk env DOMAIN=old.$D IP=192.0.2.8)"'
check "a deployment on the tree's own image is told nothing of it" eval '! grep -q "this tree is" <<<"$(mk env DOMAIN=im-prosody.$D IP=192.0.2.8 SERVER=prosody; mk show DOMAIN=im-prosody.$D)"'
# Docker writes its containers' logs without a bound unless told otherwise
printf '#!/bin/sh\n[ "$1" != info ] || { cat "%s"; exit 0; }\nexec "%s" "$@"\n' "$tmp/driver" "$here/compat/engine" > "$tmp/docker-stub"; chmod +x "$tmp/docker-stub"
logs_of() { echo "$1" > "$tmp/driver"; make -C "$t" --no-print-directory -s env DOMAIN=old.$D IP=192.0.2.8 ENGINE="$tmp/docker-stub" >/dev/null 2>&1; cat "$t/state/old.$D/compose.logs.yaml" 2>/dev/null; }
# a deployment of up to 2026.12-4: its compose.env names compose's files where they were
cp -a "$t/state/im-prosody.$D/compose.env" "$tmp/new.env"
printf 'COMPOSE_PROJECT_NAME=x\nCOMPOSE_FILE=%s\nDOMAIN=im-prosody.%s\nSERVER=prosody\n' "compose.prosody.yaml:compose.prosody-postgres.yaml:compose.prosody-mux.yaml:components/x/compose.yaml:state/x/compose.local.yaml" $D > "$t/state/im-prosody.$D/compose.env"
printf 'services:\n  mux-b:\n    extends: {file: compose.mux.yaml, service: mux}\n    ports: !reset []\n    env_file: !override\n' > "$t/state/im-prosody.$D/compose.rooms.yaml"
out=$(mk down DOMAIN=im-prosody.$D COMPOSE="echo compose-would-run" || true)
check "a compose.env of 2026.12-4: any make command writes where compose's files are now, and says so; what is not ours stays" \
    eval 'grep -q "new names now" <<<"$out" && line "$t/state/im-prosody.$D/compose.env" COMPOSE_FILE=compose.yaml:compose/prosody.yaml:compose/prosody-postgres.yaml:compose/mux.yaml:compose/prosody-mux.yaml:components/x/compose.yaml:state/x/compose.local.yaml && line "$t/state/im-prosody.$D/compose.env" COMPOSE_DIR=compose'
check "  a further domain's MUX no longer takes its service from a file that is gone" eval '! grep -q "extends\|ports" "$t/state/im-prosody.$D/compose.rooms.yaml" && grep -qF "    image: \${MUX_IMAGE:?}" "$t/state/im-prosody.$D/compose.rooms.yaml"'
sum=$(cksum < "$t/state/im-prosody.$D/compose.env"); mk down DOMAIN=im-prosody.$D COMPOSE="echo compose-would-run" >/dev/null || true
check "  once" [ "$(cksum < "$t/state/im-prosody.$D/compose.env")" = "$sum" ]
check "  the line that stops an older tree is there, and this one does not take it for the server's name" \
    eval 'grep -q "^EJABBERD_MACRO_SERVER=(nothing is written: " "$t/state/im-prosody.$D/compose.env" && [ "$(DOMAIN=im-prosody.$D sh -c "here=\$1 state=\$1/state/\$DOMAIN; . \$here/scripts/frame.sh; saved compose.env SERVER" x "$t")" = prosody ]'
rm "$t/state/im-prosody.$D/compose.rooms.yaml"; cp -a "$tmp/new.env" "$t/state/im-prosody.$D/compose.env"
check "every compose file in compose/ is named by a server's or a part's description, and what those name is there" eval '
    named=$(sed -n "s/^\(compose\|without\|server_\)[a-z_0-9]*=//p" "$root"/components/*/component "$root"/*/server | cat - <(grep -oh "echo compose/[a-z-]*.yaml" "$root"/components/*/env.sh | cut -c6-) | tr : "\n" | sort -u)
    [ -z "$(comm -13 <(echo "$named") <(cd "$root" && ls compose/*.yaml | sort))" ] && for f in $named; do [ -f "$root/$f" ] || { echo "$f?"; exit 1; }; done'
check "on a Docker with its own log, json-file, each service's is \`local\`, which has a bound" \
    eval 'out=$(logs_of json-file); for s in ejabberd apushd postgres mux mux-tls tackygram; do grep -qxF "  $s: {logging: {driver: local}}" <<<"$out" || exit 1; done
          grep -q "^COMPOSE_FILE=compose.yaml:state/old.$D/compose.logs.yaml:compose/ejabberd.yaml:" "$t/state/old.$D/compose.env"'
check "another one is left, and the file goes" eval '[ -z "$(logs_of journald)" ] && ! grep -q compose.logs "$t/state/old.$D/compose.env"'
printf '#!/bin/sh\ncase $1 in image|pull) echo "no route to $3" >&2; exit 125 ;; esac\nexec "%s" "$@"\n' "$here/compat/engine" > "$tmp/docker-away"; chmod +x "$tmp/docker-away"
away() { make -C "$t" --no-print-directory -s env IP=192.0.2.8 ENGINE="$tmp/docker-away" REGISTRY=registry.example.org/im "$@" 2>&1; }
was=$(cd "$t/state/old.$D" && find . -type f -exec cksum {} + | sort)
check "an image that cannot be fetched stops make env before it writes a file" \
    eval 'out=$(away DOMAIN=old.$D IMAGE=registry.example.org/im/server:none || true); grep -q "the image registry.example.org/im/server:none is not here and cannot be fetched .*Nothing was written" <<<"$out" &&
          [ "$(cd "$t/state/old.$D" && find . -type f -exec cksum {} + | sort)" = "$was" ] && ! away DOMAIN=away.$D >/dev/null && [ ! -e "$t/state/away.$D/compose.env" ] && [ ! -e "$t/state/away.$D/secrets.env" ]'
pub() { make -C "$t" --no-print-directory -s publish ENGINE="echo engine-would-run" REGISTRY=registry.example.org/im "$@" 2>&1; }
check "make publish away from a release tag pushes nothing, and says that :latest is not moved" \
    eval 'out=$(pub VERSION=2026.12-3-3-gabc || true); grep -q "not at a release tag" <<<"$out" && ! grep -q engine-would-run <<<"$out"'
check "at a release tag it pushes that one name" \
    eval '[ "$(pub VERSION=2026.12-3)" = "engine-would-run push registry.example.org/im/anotherim-server:2026.12-3" ]'
# ejabberd runs on the image's own file unless ROOMS=mux (WITH_MUX=yes) or more domains ask for another, so that a change of the
# file and a reload reach it; the guests' lines are in force with ENABLE_GUESTS=1 alone
runs_on() {     # runs_on SETTING...: what the entry point makes of ejabberd.yml: the file it runs on, and whether mod_guests is in it
    mkdir -p "$t/ep"; sed "s#/opt/ejabberd/conf/ejabberd.yml#$root/ejabberd/ejabberd.yml#; s#/tmp/ejabberd#$t/ep/ejabberd#g" "$root/ejabberd/entrypoint.sh" |
        sed -n '/^conf=/,/^# A cluster/p' > "$t/ep/part"
    env "$@" EJABBERD_MACRO_XMPP_DOMAINS='["a"]' bash -c '. "$0"; echo "$(basename "$main") $(grep -c "^  mod_guests:" "$main")"' "$t/ep/part"
}
check "ejabberd by default: its own file, no mod_guests" [ "$(runs_on GUESTS_ENABLED=0)" = "ejabberd.yml 0" ]
check "with ROOMS=mux a copy, without guests too" [ "$(runs_on ROOMS=mux GUESTS_ENABLED=0)" = "ejabberd-main.yml 0" ]
check "with ENABLE_GUESTS=1 mod_guests, and in a state from before that word" \
    [ "$(runs_on ROOMS=mux GUESTS_ENABLED=1) $(runs_on ROOMS=mux)" = "ejabberd-main.yml 1 ejabberd-main.yml 1" ]
# ENABLE_GUESTS: the same on every server
for s in ejabberd prosody openfire; do
    g=$t/state/gu-$s.$D
    genv() { mk env DOMAIN=gu-$s.$D IP=192.0.2.8 "$@" 2>&1; }
    takes() { line "$g/settings.env" GUESTS_ENABLED=$1 && line "$g/mux/env" "MUX_WEB=$2" && { [ $s != ejabberd ] || { [ $1 = 1 ] && echo "[sql, anonymous]" || echo sql; } | grep -xF "$(sed -n s/^EJABBERD_MACRO_AUTH_METHOD=//p "$g/settings.env")" >/dev/null; }; }
    check "SERVER=$s: guests in the server's own rooms are refused, and nothing is written" \
        eval 'grep -q "ENABLE_GUESTS=yes needs WITH_MUX=yes" <<<"$(genv SERVER=$s ENABLE_GUESTS=1 || true)" && [ ! -e "$g" ]'
    genv SERVER=$s WITH_MUX=yes >/dev/null
    check "$s: a new deployment with WITH_MUX=yes takes none, and MUX names no web app for them" takes 0 ""
    genv ENABLE_GUESTS=1 GUESTS_WEB=https://im.example.net/ GUESTS_DIFFICULTY=4 >/dev/null; genv >/dev/null
    check "$s: turned on, kept" eval 'takes 1 https://im.example.net/ && line "$g/settings.env" GUESTS_DIFFICULTY=4'
    genv ENABLE_GUESTS=0 >/dev/null; genv >/dev/null
    check "$s: turned off, kept" takes 0 ""
    genv ENABLE_GUESTS=1 >/dev/null
    check "$s: on again, with the web app there was" takes 1 https://im.example.net/
    out=$(genv WITH_MUX=no)
    check "$s: gone with the rooms that took them, and said" eval 'line "$g/settings.env" GUESTS_ENABLED=0 && grep -q "ENABLE_GUESTS=no now" <<<"$out"'
done
check "ENABLE_GUESTS is yes or no; GUESTS_DIFFICULTY has a bound" \
    eval 'grep -q "ENABLE_GUESTS is yes or no, not .perhaps." <<<"$(genv WITH_MUX=yes ENABLE_GUESTS=perhaps || true)" && grep -q "GUESTS_DIFFICULTY is auto" <<<"$(genv WITH_MUX=yes ENABLE_GUESTS=1 GUESTS_DIFFICULTY=17 || true)"'
# REGISTRATION and what belongs to it: the same words on every server
r=$t/state/reg.$D
renv() { mk env DOMAIN=reg.$D IP=192.0.2.8 "$@"; }
told() { sed -n '/^REGISTRATION/p; /^CAPTCHA_ENABLED=0/p' "$r/settings.env" | grep -v INTERVAL | paste -sd' ' -; }
no() { # no WORDS SETTING...: refused with these words, the state as it was
    local words=$1 was said; shift; was=$(cksum "$r/settings.env")
    said=$(renv "$@" 2>&1 || true)
    check "$* is refused: $words" eval 'grep -q "make env: .*$words" <<<"$said" && [ "$(cksum "$r/settings.env")" = "$was" ]' || :
}
for s in ejabberd prosody openfire; do
    rm -rf "$r"; renv SERVER=$s >/dev/null
    check "SERVER=$s: a new deployment, restricted by invitation" [ "$(told)" = "REGISTRATION=restricted REGISTRATION_VIA=invite" ]
    renv REGISTRATION_VIA=captcha,invite CAPTCHA_DIFFICULTY=5 >/dev/null; renv >/dev/null
    check "$s: the ways, in one order, kept" eval '[ "$(told)" = "REGISTRATION=restricted REGISTRATION_VIA=invite captcha" ] && line "$r/settings.env" CAPTCHA_DIFFICULTY=5'
    renv REGISTRATION= REGISTRATION_VIA= >/dev/null
    check "$s: given empty is not given" [ "$(told)" = "REGISTRATION=restricted REGISTRATION_VIA=invite captcha" ]
    no "ENABLE_CAPTCHA=no asks nothing" ENABLE_CAPTCHA=0
    renv ENABLE_CAPTCHA=0 REGISTRATION_VIA=invite >/dev/null
    check "$s: no CAPTCHA, by invitation" [ "$(told)" = "REGISTRATION=restricted CAPTCHA_ENABLED=0 REGISTRATION_VIA=invite" ]
    renv CAPTCHA_TYPE=image REGISTRATION_VIA=captcha >/dev/null; renv >/dev/null
    check "$s: a picture in place of the proof, kept, and make show says so" eval 'line "$r/settings.env" CAPTCHA_ENABLED=image && line "$r/settings.env" REGISTRATION_VIA=captcha && grep -q "CAPTCHA_TYPE  *image: the text of a picture" <<<"$(mk show DOMAIN=$(basename "$r"))"'
    no "CAPTCHA_DIFFICULTY is the proof of work's, and CAPTCHA_TYPE=image" CAPTCHA_DIFFICULTY=5
    renv ENABLE_CAPTCHA=1 REGISTRATION=closed >/dev/null
    check "$s: closed" [ "$(told)" = "REGISTRATION=closed" ]
    no "REGISTRATION is closed" REGISTRATION_VIA=invite
    renv REGISTRATION=restricted >/dev/null
    check "$s: and restricted again, by invitation" [ "$(told)" = "REGISTRATION=restricted REGISTRATION_VIA=invite" ]
    no "is for a server that federates with nobody" REGISTRATION=open
done
rm -rf "$r"; renv ENABLE_FEDERATION=no >/dev/null
check "open with ENABLE_FEDERATION=no is taken, and said loudly" eval 'grep -q "makes as many accounts as they like" <<<"$(renv REGISTRATION=open)" && [ "$(told)" = REGISTRATION=open ]'
no "is for a server that federates with nobody" ENABLE_FEDERATION=yes FEDERATION_DOMAINS=
renv REGISTRATION=restricted >/dev/null
no "one or more of invite, captcha and lan, not .friends." REGISTRATION_VIA=friends
no "closed, restricted or open, not .yes." REGISTRATION=yes
no "1 to 16, not .0.: ENABLE_CAPTCHA=no asks nothing" CAPTCHA_DIFFICULTY=0
no "1 to 16" CAPTCHA_DIFFICULTY=17
check "the older words are taken, each said with the new one" \
    eval 'for w in "OPEN_REGISTRATION=1 is REGISTRATION_VIA=invite,captcha now" "USER_INVITES is ENABLE_INVITES now" "POW_DIFFICULTY is CAPTCHA_DIFFICULTY now" "REGISTRATION_TIMEOUT is REGISTRATION_INTERVAL now"; do
              grep -q "make env: $w" <<<"$(renv OPEN_REGISTRATION=1 USER_INVITES=0 POW_DIFFICULTY=3 REGISTRATION_TIMEOUT=60)" || exit 1; done
          [ "$(told)" = "REGISTRATION=restricted REGISTRATION_VIA=invite captcha" ] && line "$r/settings.env" INVITES_ENABLED=0 && line "$r/settings.env" CAPTCHA_DIFFICULTY=3 && line "$r/settings.env" REGISTRATION_INTERVAL=60'
check "  0 of the proof of work: ENABLE_CAPTCHA=0" eval 'grep -q "POW_DIFFICULTY=0 is ENABLE_CAPTCHA=no now" <<<"$(renv OPEN_REGISTRATION=0 POW_DIFFICULTY=0)" && [ "$(told)" = "REGISTRATION=restricted CAPTCHA_ENABLED=0 REGISTRATION_VIA=invite" ]'
renv ENABLE_CAPTCHA=1 >/dev/null
no "ENABLE_INVITES is yes or no, not .perhaps." ENABLE_INVITES=perhaps
no "needs your networks" REGISTRATION_VIA=lan
no "not among the ways" REGISTRATION_LAN=10.0.0.0/8
for n in 0.0.0.0/0 10.0.0.0/7 ::/0 fc00::/6 ::/7 100::/7 1::/8 ::ffff:0:0/96 ::ffff:c0a8:0/112 ::1 0:0:0:0:0:ffff:c0a8:0/112 12345::/32 chat.example.org 192.168.1/24; do no "networks such as" REGISTRATION_VIA=lan REGISTRATION_LAN=$n; done
# an engine by its name, for what it says of the clients' addresses
for e in podman docker; do printf '#!/bin/sh\n[ "$1" = info ] || exec "%s" "$@"\n[ -n "$SAYS" ] && echo "$SAYS"\n' "$here/compat/engine" > "$t/$e"; chmod +x "$t/$e"; done
printf '#!/bin/sh\ncase "$*" in *addr*) echo "2: eth0    inet 192.168.1.5/24 scope global eth0"; echo "1: lo    inet6 ::1/128 scope host" ;; *-4*) echo "default via 192.168.1.1 dev eth0"; echo "172.20.0.0/16 via 192.168.1.9 dev eth0" ;; *-6*) echo "2001:db8::/32 via fd00:1::1 dev eth0" ;; esac\n' > "$t/iproute"; chmod +x "$t/iproute"
export IPROUTE=$t/iproute
lan() { SAYS=$2 ASKED=$t/$1 renv REGISTRATION_VIA="invite lan" REGISTRATION_LAN="192.168.0.0/16,fd00::/8" 2>&1 || true; }
check "lan under rootless Podman is refused: it hides the clients' addresses" grep -q "does nothing with rootless Podman: it hides" <<<"$(lan podman rootless=true)"
check "and under rootless Docker" grep -q "does nothing with rootless Docker" <<<"$(lan docker 'system=Debian [name=seccomp name=rootless]')"
check "and in Docker Desktop" grep -q "does nothing with Docker Desktop" <<<"$(lan docker 'system=Docker Desktop [name=seccomp]')"
check "an engine that does not answer: it goes on, and says what then holds" grep -q "did not say whether it hides" <<<"$(lan podman '')"
out=$(lan docker 'system=Debian [name=seccomp]')
check "under Docker as root it is taken, the host and every router of its routes beside the networks" \
    eval '[ -z "$(grep REGISTRATION <<<"$out")" ] && [ "$(told)" = "REGISTRATION=restricted REGISTRATION_VIA=invite lan REGISTRATION_LAN=192.168.0.0/16 fd00::/8 REGISTRATION_NOT_LAN=192.168.1.1 192.168.1.5 192.168.1.9 fd00:1::1" ]'
IPROUTE=false
check "where they cannot be read, that is said" grep -q "could not be read" <<<"$(lan docker 'system=Debian [name=seccomp]')"
unset IPROUTE
mkdir -p "$t/net"
printf 'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\neth0\t00000000\t0100590A\t0003\t0\t0\t0\t00000000\t0\t0\t0\neth0\t0000590A\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n' > "$t/net/route"
printf 'fd000089000000000000000000000000 40 00000000000000000000000000000000 00 00000000000000000000000000000000 00000100 00000001 00000000 00000001     eth0\n00000000000000000000000000000000 00 00000000000000000000000000000000 00 fd000089000000000000000000000001 00000400 00000001 00000000 00000003     eth0\n00000000000000000000000000000001 80 00000000000000000000000000000000 00 00000000000000000000000000000000 00000000 00000002 00000000 80200001       lo\n' > "$t/net/ipv6_route"
check "own-networks.sh reads the container's networks from the kernel's routes" \
    [ "$(PROC=$t/net "$root/scripts/own-networks.sh")" = "10.89.0.0/24 fd00:0089:0000:0000:0000:0000:0000:0000/64" ]
check "and what it cannot read is every address" [ "$(PROC=$t/none "$root/scripts/own-networks.sh")" = "0.0.0.0/0 ::/0" ]
mkdir -p "$t/empty"; echo Iface > "$t/empty/route"; : > "$t/empty/ipv6_route"
check "nothing found too" [ "$(PROC=$t/empty "$root/scripts/own-networks.sh")" = "0.0.0.0/0 ::/0" ]
# the entry points where the script prints nothing, and where it fails
mkdir -p "$t/bin"
for how in "exit 0" "echo 10.0.0.0/8; exit 1"; do
    printf '#!/bin/sh\n%s\n' "$how" > "$t/bin/own-networks.sh"; chmod +x "$t/bin/own-networks.sh"
    check "ejabberd's entry point then takes every address ($how)" \
        eval '[ "$(PATH=$t/bin:$PATH bash -c "$(sed -n "/^yaml_list()/p; /^own=/p" "$root/ejabberd/entrypoint.sh"); yaml_list \$own")" = "[\"0.0.0.0/0\", \"::/0\"]" ]'
    check "Prosody's too" eval '[ "$(PATH=$t/bin:$PATH bash -c "$(sed -n "/^REGISTRATION_OWN=/p" "$root/prosody/entrypoint.sh")
echo \$REGISTRATION_OWN")" = "0.0.0.0/0 ::/0" ]'
done
# openfirectl: only what the admin API did is said to be done. Its curl here answers with $CODE; 000 is no connection
mkdir -p "$tmp/ctl"; cat > "$tmp/ctl/curl" <<'EOF'
#!/bin/sh
cat >/dev/null; to= format=
while [ $# -gt 0 ]; do case $1 in -o) to=$2; shift ;; -w) format=$2; shift ;; esac; shift; done
[ -n "$to" ] || [ "$CODE" = 000 ] || printf %s "$BODY"
printf "$(printf %s "$format" | sed 's/%{http_code}/%s/')" "$CODE"
case $CODE in 000) echo "curl: (7) Failed to connect" >&2; exit 7 ;; [45]*) echo "curl: (22) The requested URL returned error: $CODE" >&2; exit 22 ;; esac
EOF
chmod +x "$tmp/ctl/curl"
octl() { rc=0; out=$(PATH=$tmp/ctl:$PATH API_SECRET=x CODE=$1 BODY=$2 sh "$root/openfire/openfirectl" "${@:3}" 2>"$tmp/ctl/err") || rc=$?; err=$(cat "$tmp/ctl/err"); }
for w in "register ann pw" "password ann pw" "unregister ann" "users" "api GET sessions"; do
    ok=1
    for code in 302 000; do octl $code moved $w; [ $rc != 0 ] && [ -z "$out" ] && grep -q "Openfire is still starting" <<<"$err" || ok=0; done
    check "openfirectl ${w%% *}: a redirection or no answer is an error, and nothing is said to be done" [ $ok = 1 ]
    for code in 404 409; do octl $code '{"message":"no"}' $w; [ $rc = $([ "${w%% *}" = unregister ] && echo 1 || echo 22) ] && ! grep -q "is registered\|new password\|is deleted\|still starting" <<<"$out$err" || ok=0; done
    [ "$w" = users ] || grep -qxF '{"message":"no"}' <<<"$out" || ok=0
    check "  refused: an error, with the answer" [ $ok = 1 ]
done
octl 201 "" register ann pw; check "  registered" [ "$rc $out" = "0 ann is registered" ]
octl 200 "" password ann pw; check "  a new password" [ "$rc $out" = "0 ann has a new password" ]
octl 200 "" unregister ann; check "  deleted" [ "$rc $out" = "0 ann is deleted" ]
octl 200 '{"users":[{"username":"ann","name":"Ann"},{"username":"bob"}]}' users; check "  listed" [ "$rc $(xargs <<<"$out")" = "0 ann bob" ]
octl 200 '{"a":1}' api GET sessions; check "  any other call: the answer" [ "$rc $out" = '0 {"a":1}' ]
octl 200 OK status; a="$rc $out"; octl 302 moved status; check "  status: running, or not ready" [ "$a, $rc $out" = "0 Openfire is running, 1 Openfire is not ready" ]
check "the script of the proof of work's page is ejabberd's, byte for byte" python3 - "$root" <<'PY'
import ast, re, sys
patch = open(sys.argv[1] + "/ejabberd/patches/ejabberd/06-captcha-pow-web.patch").read()
lines = re.search(r"\+pow_script\(\) ->\n\+    <<\n(.*?)\+    >>\.\n", patch, re.S).group(1).splitlines()
page = open(sys.argv[1] + "/prosody/modules/mod_captcha_pow/page.lib.lua").read()
sys.exit("".join(ast.literal_eval(l[1:].strip()) for l in lines) != page.split("[==[\n")[1].split("]==]")[0])
PY
check "env.sh, dns.sh, check.sh, show.sh, frame.sh and the Makefile are the repository's, unchanged" \
    eval 'for f in scripts/{env,dns,check,show,frame}.sh Makefile; do cmp -s "$root/$f" "$t/$f" || exit 1; done'

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
