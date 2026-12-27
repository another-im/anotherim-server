#!/usr/bin/env bash
# Where the rooms of imported servers are (docs/migrate.md, "Where the rooms
# are"): what `migrate.sh names` reads out of made-up dumps, what make env,
# make dns and the certificate make of it, what is refused, and the files the
# image's entry point writes for ejabberd; and that nothing is imported into another
# server. No container, no server.
#
#   tests/migrate-rooms.sh      `make test-migrate-rooms`
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
W=$(mktemp -d)
on_exit 'rm -rf -- "$W"'
mkdir "$W/tree" "$W/ej" "$W/pr" "$W/bin" "$W/tmp"
tar -cf - -C "$root" --exclude=./.git --exclude=./state . | tar -xf - -C "$W/tree"
cd "$W/tree"
printf '%b' 'host\tred.example\t\t\n' 'host\tshared.example\t\t\n' 'service\tred.example\tmod_muc\tmuc.red.example\n' 'service\tshared.example\tmod_muc\tconference.shared.example\n' \
    'service\tred.example\tmod_muc\tconference.first.example\n' > "$W/ej/found"
echo red.example,shared.example > "$W/ej/domain"
cat > "$W/pr/manifest.json" <<'J'
{"format":1,"hosts":{"green.example":"accounts","shared.example":"accounts","rooms.green.example":"rooms","chat.green.example":"rooms","rooms.shared.example":"rooms","upload.green.example":"rooms","rooms.other.net":"rooms","$(touch pwned).green.example":"rooms"},"counts":{"green.example":{"accounts":3},"rooms.green.example":{"rooms":2,"messages":9},"chat.green.example":{"rooms":5},"rooms.shared.example":{"rooms":50}},"left":{}}
J
more=red.example,shared.example,green.example
names() { out=$(env ENGINE=false DOMAIN=red.example DOMAINS="$more" IMPORT="$W/ej $W/pr" "$@" migrate/migrate.sh names 2>&1); }
echo "--- out of the dumps"
names A=1
check "one address: it is the main one; two: the one with more rooms; conference. where a source has it" \
    has "ROOMS_AT=muc.red.example=red.example chat.green.example=green.example" "ROOMS_ALSO=rooms.shared.example=shared.example rooms.green.example=green.example"
check "no address of another's, none this server has itself, and nothing runs" eval '! grep -q "first.example\|upload\|other.net\|touch" <<<"$out" && [ ! -e pwned ]'
names ROOMS_ALSO=rooms.other.net=green.example ROOMS_AT=rooms.green.example IMPORT_ACCEPT=rooms:muc.red.example
check "the operator's word comes first, and an address may be left behind" \
    has "ROOMS_AT=rooms.green.example=green.example" "ROOMS_ALSO=rooms.shared.example=shared.example chat.green.example=green.example rooms.other.net=green.example"
names ROOMS_ALSO=rooms.other.net || true
check "one below no domain needs the domain" grep -q "whose are the rooms at rooms.other.net" <<<"$out"

out=$(env ENGINE=false DOMAIN='' DOMAINS='' IMPORT="$W/ej $W/pr" migrate/migrate.sh names 2>&1) || true
check "without a deployment's name a domain of two sources counts once" [ "$(grep -o "=shared.example" <<<"$out" | wc -l)" = 1 ]
echo "--- make env"
# (the engine gives files to the push service's group, with podman unshare; no container)
e() { out=$(env SERVER=ejabberd ENGINE="$ENGINE" DOMAIN=red.example IP=192.0.2.1 IMAGE_DEFAULT=x/s:1 APUSHD_IMAGE_DEFAULT=x/a:1 TURN_IMAGE=x/t:1 POSTGRES_IMAGE=x/p:1 REGISTRY=r.example/x "$@" scripts/env.sh 2>&1); }
e DOMAINS=red.example,blue.example ROOMS_AT=muc.red.example ROOMS_ALSO="chat.red.example rooms.other.net=blue.example" || { echo "$out"; fail=1; }
export DOMAIN=red.example IP=192.0.2.1
out=$(scripts/dns.sh certnames)
check "the certificate has each, and no conference. where another is the main one" has "red.example muc.red.example chat.red.example blue.example conference.blue.example rooms.other.net"
out=$(scripts/dns.sh zone | tr -s ' ')
check "so has the zone" has "muc IN A 192.0.2.1" "_xmpp-server._tcp.chat IN SRV 0 5 5269 red.example." "rooms.other.net. IN A 192.0.2.1" "; rooms.other.net is in another zone: its records go there"
check "without conference.red.example" [ "$(grep -c "^conference IN A" <<<"$out")" = 1 ]
unset DOMAIN IP
refused() { local given=$1 why=$2; check "refused: $1" eval '! e "$given" && grep -q "$why" <<<"$out"'; }
refused ROOMS_AT=upload.red.example "a service of its own there"
refused ROOMS_AT=telegram.red.example "the Telegram gateway there"
refused ROOMS_ALSO=rooms.net "below none of the domains"
refused ROOMS_ALSO=conference.blue.example "given twice"
refused "ROOMS_AT=a.red.example b.red.example" "two addresses for red.example"
refused 'ROOMS_AT=$(id).red.example' "is no address for rooms"
rm state/red.example/unstarted
refused ROOMS_ALSO=chat.red.example "ROOMS_ALSO is fixed"
refused ROOMS_AT=chat2.red.example "ROOMS_AT is fixed"
check "the same again is no change" e ROOMS_AT=muc.red.example

echo "--- into ejabberd alone"
for s in prosody openfire; do
    for c in "setup IMPORT=$W/pr" "setup IMPORT=$W/pr IMPORT_DRY_RUN=yes" "env IMPORT=$W/pr"; do
        out=$(make --no-print-directory -s ${c%% *} ${c#* } SERVER=$s DOMAIN=new.example IP=192.0.2.1 ADMIN_PASSWORD=long-secret-word ENGINE="$ENGINE" 2>&1) && rc=0 || rc=$?
        check "make ${c%%/*}... with SERVER=$s: one sentence, and nothing written" eval '[ $rc != 0 ] && [ "$(grep -c "into ejabberd alone, not into $s" <<<"$out")" = 1 ] && [ "$(grep -vc "^make: \*\*\*" <<<"$out")" = 1 ] && [ -z "$(ls state | grep new.example)" ]'
    done
done
for c in setup env "setup IMPORT_DRY_RUN=yes"; do for w in "WITH_SSO=yes SSO_PROVIDER=oidc" AUTHENTICATION=oidc AUTHENTICATION=keycloak; do
    out=$(make --no-print-directory -s $c IMPORT=$W/pr $w DOMAIN=new.example IP=192.0.2.1 ADMIN_PASSWORD=long-secret-word ENGINE="$ENGINE" 2>&1) && rc=0 || rc=$?
    check "make $c IMPORT=... with one sign-on ($w): refused, and nothing written" eval '[ $rc != 0 ] && grep -q "with WITH_SSO=yes they sign on elsewhere" <<<"$out" && [ -z "$(ls state | grep new.example)" ]'
done; done
echo "--- the image's entry point"
cp ejabberd/ejabberd.yml "$W/"
sed "s|/tmp/|@T@/|g; s|/opt/ejabberd/conf/ejabberd.yml|$W/ejabberd.yml|; s|@T@/|$W/tmp/|g" ejabberd/entrypoint.sh > "$W/entry.sh"
printf '#!/bin/sh\n' | tee "$W/bin/own-networks.sh" > "$W/bin/ejabberdctl"; chmod +x "$W"/bin/*
entry() { rm -f "$W"/tmp/*; env -i PATH="$W/bin:$PATH" EJABBERD_MACRO_XMPP_DOMAIN=red.example EJABBERD_MACRO_UPLOAD_URL=https://upload.red.example/files/ "$@" sh "$W/entry.sh" status >/dev/null; }
entry ROOMS_AT=muc.red.example=red.example ROOMS_ALSO="chat.red.example=red.example rooms.other.net=blue.example" EJABBERD_MACRO_XMPP_DOMAINS='["red.example", "blue.example"]'
out=$(cat "$W/tmp/ejabberd-hosts.yml")
check "each domain's mod_muc has its own addresses, the main one first" has '        hosts: ["muc.red.example", "chat.red.example"]' '        hosts: ["conference.blue.example", "rooms.other.net"]'
check "new rooms are refused at the further ones alone" [ "$(grep -B1 'access_create: none' <<<"$out" | tr -d ' \n-')" = '"chat.red.example":access_create:none"rooms.other.net":access_create:none' ]
check "and no mod_muc is left for all" eval '! grep -q "^  mod_muc:" "$W/tmp/ejabberd-main.yml" && grep -q "^  mod_muc_admin:" "$W/tmp/ejabberd-main.yml"'
entry A=1
check "without them nothing is made" [ -z "$(ls "$W/tmp")" ]
[ "$fail" = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit "$fail"
