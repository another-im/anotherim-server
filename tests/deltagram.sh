#!/usr/bin/env bash
# The mail side (WITH_MAIL=1) without its images: `make test-deltagram`
# (tests/deltagram.sh). Nothing runs but the short containers make env and
# make up themselves run, in a stand-in image built here on Debian's slim
# base: a shell script `postimeesd` that makes keys as the real one does and
# answers for an old gateway's queue, and one file of the server's image.
# tests/component.sh has the settings; tests/mail.sh the live run.
#
# Checked: the two keys, made once (over a half-made one), 65534's and 0400;
# compose config on each server, with web mail and with TLS_CERTS=acme: the
# mail ports on the mail server alone, nobody but the two at their sockets, the
# keys read-only; and the way from 0.0.6:
# make env refuses while mails wait in the old queue, with their number and
# both ways out, before it writes anything, and the old gateway goes on; make
# up looks once more, changes nothing while the deployment runs and never
# keeps the server from coming up; nothing is dropped but with
# DROP_OLD_QUEUE=1; an image of the older line, and a store that is not there,
# are refused.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
BASE_IMAGE=${BASE_IMAGE:-docker.io/library/debian:trixie-slim}
D=deltagram-rig-$$.test IP=192.0.1.25
STAND=localhost/anotherim-deltagram-standin:$$
OLD=localhost/anotherim-deltagram-old:$$
project=anotherim-deltagram-rig-$$-test    # as make env names it: each run has its own, two at once would take the volume from each other
volume=${project}_deltagram
ctx=$(mktemp -d)
wipe() { for s in "$root"/state/{e,p,o}."$D" "$root/state/$D"; do [ ! -d "$s" ] || rm -rf -- "$s" 2>/dev/null || "$ENGINE" unshare rm -rf -- "$s"; done; }
cleanup() {
    [ -z "${old:-}${server:-}" ] || "$ENGINE" rm -fv ${old:-} ${server:-} >/dev/null 2>&1 || true
    "$ENGINE" volume rm -f "$volume" >/dev/null 2>&1 || true
    "$ENGINE" rmi -f "$STAND" "$OLD" >/dev/null 2>&1 || true
    wipe; rm -rf -- "$ctx"
}
on_exit cleanup nohup
wipe
cat > "$ctx/postimeesd" <<'EOF'
#!/bin/sh
# stands for deltagram's engine: DELTAGRAM_LMTP
set -eu
case ${1:-} in keygen|dkim-keygen)
    cmd=$1; shift; out= owner=
    while [ $# -gt 0 ]; do case $1 in -o) out=$2 ;; -owner) owner=$2 ;; esac; shift 2; done
    [ ! -e "$out" ] || { echo "postimeesd: $out is there" >&2; exit 2; }
    (umask 077; head -c 300 /dev/urandom | base64 > "$out")
    [ -z "$owner" ] || { chown "$owner" "$out"; chmod 0400 "$out"; }
    [ $cmd = keygen ] || printf 'a word before\nv=DKIM1; k=rsa; p=%s\n' "$(head -c 294 /dev/urandom | base64 -w0)"
    exit 0 ;;
esac
[ -r "$CREDENTIALS_DIRECTORY/gateway-key" ] || { echo "postimeesd: no key" >&2; exit 1; }
q=/var/lib/deltagram/queue
[ ! -s $q ] || case " $* " in
    *" -drop-old-queue "*) echo 'level=WARN msg="a mail of the old queue dropped" acc=ann' >&2; : > $q ;;
    *) echo "postimeesd: the queue of the earlier version (0.0.6) still holds $(cat $q) mails of 2 accounts, and this version does not send them" >&2; exit 1 ;;
esac
EOF
# (the label makes the image this run's own: two runs at once would else have one image, and the first to end takes it away)
cat > "$ctx/Containerfile" <<EOF
FROM $BASE_IMAGE
LABEL run=$project
COPY --chmod=0755 postimeesd /usr/local/bin/postimeesd
RUN echo '# adapter.sock' > /usr/local/bin/adapter && mkdir -p /opt/ejabberd/conf /var/lib/deltagram && chown 65534:65534 /var/lib/deltagram \
 && echo '{global_routes: false, hosts: DELTA_COMPONENT} REGISTRATION_WAYS' > /opt/ejabberd/conf/ejabberd.yml
USER 65534:65534
VOLUME /var/lib/deltagram
EOF
"$ENGINE" build -q -t "$STAND" -f "$ctx/Containerfile" "$ctx" >/dev/null
printf 'FROM %s\nUSER 0\nRUN echo "an older engine" > /usr/local/bin/postimeesd\nUSER 65534:65534\nENTRYPOINT ["sleep", "infinity"]\n' "$STAND" > "$ctx/Containerfile"
"$ENGINE" build -q -t "$OLD" -f "$ctx/Containerfile" "$ctx" >/dev/null

line() { grep -qxF "$2" "$1"; }
menv() {    # menv DOMAIN SETTING...: make env there, with the stand-ins
    local d=$1; shift
    make -C "$root" --no-print-directory -s env DOMAIN=$d IP=$IP ENGINE="$ENGINE" IMAGE="$STAND" APUSHD_IMAGE=x ENABLE_MAIL_FOR_STRANGERS=1 \
        DELTAGRAM_IMAGE="$STAND" MAILHOST_IMAGE="$STAND" WEBMAIL_IMAGE="$STAND" "$@" 2>&1
}
made() {    # the same where it has to go well: its words are shown when it does not
    local rc=0; menv "$@" > "$ctx/said" || rc=$?
    [ $rc = 0 ] || { echo "make env $*: status $rc"; tail -5 "$ctx/said"; return $rc; }
}
keys() {    # owner, mode and checksum of the two keys, as the container sees them
    "$ENGINE" run --rm --user 0 --entrypoint sh -v "$root/state/$1/deltagram:/k:ro,Z" "$STAND" \
        -c 'for f in key dkim.pem; do echo "$f $(stat -c "%u:%g %a" /k/$f) $(cksum < /k/$f)"; done'
}

# --- the keys
mkdir -p "$root/state/e.$D/deltagram"; echo half > "$root/state/e.$D/deltagram/dkim.pem.tmp"    # a make env cut short
made e.$D WITH_MAIL=1 MAIL_ADMIN=ann
first=$(keys e.$D); sed 's/^/      /' <<<"$first"
check "both keys are 65534's and 0400, a half-made one made anew" [ "$(grep -c ' 65534:65534 400 ' <<<"$first")" = 2 ]
made e.$D WITH_WEBMAIL=1 TLS_CERTS=acme
check "a second make env keeps them" [ "$(keys e.$D)" = "$first" ]
make -C "$root" --no-print-directory -s dns DOMAIN=e.$D IP=$IP WITH_MAIL=1 > "$ctx/zone"
dkim() {    # the zone's DKIM record is the value dkim-keygen printed last, in strings of 250 at most
    local s; s=$(sed -n 's/^deltagram\._domainkey  *IN TXT  *//p' "$ctx/zone" | grep -o '"[^"]*"')
    [ "$(wc -l <<<"$s")" -ge 2 ] && ! awk 'length > 252 { b = 1 } END { exit !b }' <<<"$s" &&
        [ "$(tr -d '"\n' <<<"$s")" = "$(tail -n 1 "$root/state/e.$D/deltagram/dkim.txt")" ]
}
check "the DKIM record is the last line dkim-keygen printed, in strings a DNS server takes" dkim

# --- compose config
made p.$D SERVER=prosody WITH_MAIL=1 MAIL_ADMIN=ann WITH_WEBMAIL=1
made o.$D SERVER=openfire WITH_MAIL=1 MAIL_ADMIN=ann
shape() {   # shape SERVER: what $ctx/config has, by its JSON
    "$ENGINE" run --rm -i --network none "$PYTHON_IMAGE" python3 -c '
import json, sys
c = json.load(sys.stdin)["services"]; s = sys.argv[1]; mail = {25, 465, 993, 995}
ports = lambda n: {int(p["published"]) for p in c[n].get("ports") or [] if "-" not in str(p["published"])}
assert sorted(n for n in c if any(v.get("source") == "mail-run" for v in c[n].get("volumes") or [])) == ["deltagram", "mailhost"], list(c)
assert not any(c[n].get("network_mode") for n in ("deltagram", "mailhost")), "a shared network"
assert ports("mailhost") == mail, ports("mailhost")
nets = lambda n: set(c[n].get("networks") or {"default"})
assert nets("mailhost") - {"webmail"} == {"mail", "signin"}, nets("mailhost")
assert sorted(n for n in c if "signin" in nets(n)) == sorted([s, "mailhost"]) and nets(s) == {"default", "signin"}
assert not ports(s) & mail, ports(s)
g = c["deltagram"]
assert g["command"][g["command"].index("-host") + 1] == s, g["command"]
assert all(v.get("read_only") for v in g["volumes"] if v["target"].startswith("/run/credentials")), g["volumes"]
assert "webmail" not in c or (all(p["host_ip"] == "127.0.0.1" for p in c["webmail"]["ports"]) and set(c["webmail"]["networks"]) == {"webmail-out", "webmail"})
' "$1" < "$ctx/config"
}
for w in "e ejabberd" "p prosody" "o openfire"; do
    set -- $w
    if (cd "$root" && $COMPOSE --env-file "state/$1.$D/compose.env" config --format json 2>/dev/null) > "$ctx/config"; then r=0; else r=1; fi
    check "$2: compose takes the files" [ $r = 0 ]
    check "$2: the mail server alone publishes 25, 465, 993, 995, and only it and the gateway have the volume of their sockets; it is not on the deployment's network; the keys are read-only; the gateway is told the server by name" \
        shape "$2"
done
check "TLS_CERTS=acme on ejabberd: the copier sees the database volume, where the certificate is" \
    eval 'grep -q "^COMPOSE_FILE=.*compose/deltagram.yaml:compose/ejabberd-deltagram.yaml:compose/deltagram-acme.yaml" "$root/state/e.$D/compose.env"'

# --- from 0.0.6: the state and the volume as that line left them, its gateway running
s=$root/state/$D
made $D
mkdir -p "$s/deltagram"; echo key > "$s/deltagram/key"; echo pem > "$s/deltagram/dkim.pem"; echo 'v=DKIM1; p=x' > "$s/deltagram/dkim.txt"
printf '%s\n' "DELTAGRAM_DOMAIN=delta.$D" "MAIL_DOMAIN=$D" COMPONENT_SECRET=dx LEGACY_MX= SMARTHOST= > "$s/deltagram/env"
sed -i 's|^COMPOSE_FILE=.*|&:compose/deltagram.yaml:compose/ejabberd-deltagram.yaml|' "$s/compose.env"; echo "DELTAGRAM_IMAGE=$OLD" >> "$s/compose.env"
up() { DOMAIN=$D ENGINE="$ENGINE" "$@" "$root/scripts/up.sh" 2>&1; }
sum() { (cd "$s" && find . -type f ! -name '*.tmp' | sort | xargs cksum) | cksum; }
queue() { "$ENGINE" exec "$old" sh -c "$1 /var/lib/deltagram/queue"; }
runs() { [ "$("$ENGINE" inspect -f '{{.State.Running}}' "$old")" = true ]; }
was=$(sum)
rc=0; out=$(menv $D MAIL_ADMIN=ann) || rc=$?; grep '^make env' <<<"$out" | tail -1 | cut -c1-300 | sed 's/^/      /'
check "the old store is not there: make env refuses, never an empty start, and writes nothing" \
    eval '[ $rc != 0 ] && grep -q "0.1 would start with an empty one" <<<"$out" && [ "$(sum)" = "$was" ] && ! "$ENGINE" volume inspect "$volume" >/dev/null 2>&1'
"$ENGINE" volume create "$volume" >/dev/null
old=$("$ENGINE" run -d --init --label com.docker.compose.project=$project --label com.docker.compose.service=deltagram -v "$volume:/var/lib/deltagram" "$OLD")
queue 'echo 7 >'
rc=0; out=$(menv $D MAIL_ADMIN=ann) || rc=$?; grep '^make env' <<<"$out" | tail -1 | sed 's/^/      /'
check "seven mails wait in the old queue: make env refuses before it writes anything, with their number and the two ways" \
    eval '[ $rc != 0 ] && grep -q "7 mails of 2 accounts still wait to be sent in the queue of $OLD" <<<"$out" && grep -q "Nothing was written, and the old gateway goes on sending" <<<"$out" && grep -q "DROP_OLD_QUEUE=1" <<<"$out" && [ "$(sum)" = "$was" ]'
check "nothing was dropped, and the old gateway runs again" eval 'runs && [ "$(queue cat)" = 7 ]'
queue ': >'
rc=0; out=$(menv $D MAIL_ADMIN=ann) || rc=$?
check "an empty queue: it is taken over, the old gateway runs on until make up" eval '[ $rc = 0 ] && runs && [ "$(cat "$s/deltagram/old-queue")" = "$OLD" ]'
queue 'echo 3 >'
server=$("$ENGINE" run -d --init --label com.docker.compose.project=$project --label com.docker.compose.service=ejabberd "$OLD")
rc=0; out=$(up env) || rc=$?; tail -1 <<<"$out" | sed 's/^/      /'
check "mails came since, and the deployment runs: make up changes nothing, the old gateway goes on" \
    eval '[ $rc != 0 ] && grep -q "3 mails of 2 accounts still wait" <<<"$out" && runs && [ "$(queue cat)" = 3 ]'
"$ENGINE" rm -fv "$server" "$old" >/dev/null; old=
rc=0; out=$(up env) || rc=$?; tail -1 <<<"$out" | sed 's/^/      /'
check "the same after make down (a backup's end): everything else comes up, the new gateway alone waits, nothing is dropped" \
    eval '[ $rc = 0 ] && grep -q "WARNING: 3 mails of 2 accounts still wait .* The server and everything else starts now" <<<"$out" && [ -s "$s/deltagram/old-queue" ]'
server=$("$ENGINE" run -d --init --label com.docker.compose.project=$project --label com.docker.compose.service=ejabberd "$OLD")
old=$("$ENGINE" run -d --init --entrypoint sleep --label com.docker.compose.project=$project --label com.docker.compose.service=deltagram "$STAND" 600)
rc=0; out=$(up env) || rc=$?
check "and at the next make up, with the server and the waiting new gateway there: not refused, and no word of an old gateway that goes on" \
    eval '[ $rc = 0 ] && grep -q "WARNING: 3 mails" <<<"$out" && ! grep -q "goes on sending" <<<"$out"'
"$ENGINE" rm -fv "$server" "$old" >/dev/null; old= server=
rc=0; out=$(up env DROP_OLD_QUEUE=1) || rc=$?
check "DROP_OLD_QUEUE=1: they are dropped, with the engine's log of each, and make up goes on" \
    eval '[ $rc = 0 ] && grep -q "old queue dropped" <<<"$out" && [ ! -e "$s/deltagram/old-queue" ]'
rc=0; out=$(up env) || rc=$?
check "from then on it looks no more" eval '[ $rc = 0 ] && [ -z "$out" ]'
made $D DELTAGRAM_IMAGE="$OLD"
check "an image of the older line is refused by make up, whatever its name" grep -q "does not go with this tree: it is of the line before 0.1" <<<"$(up env || true)"

[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
