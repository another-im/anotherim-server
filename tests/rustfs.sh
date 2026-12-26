#!/usr/bin/env bash
# The store of the parts that keep files (components/rustfs), without any
# such part: two made up ones, alpha and beta, in a copy of the tree.
#
#   tests/rustfs.sh            `make test-rustfs`; no XMPP server, ~2 min
#   DRY=1 tests/rustfs.sh      make env, dns and compose's files alone; no image
#
# Dry: nothing of it without a part that stores; RUSTFS=1 is refused; with one
# or two parts one RustFS, a bucket, key and network each; keys kept, 0600; a
# store elsewhere and no RustFS; refusals; a started deployment is not moved
# from one to the other. Live: a part does all it needs in its own bucket and
# nothing at the other's or beyond (tests/rustfs.py: read, write, list, delete,
# pieces, copies, paths with dots, policies, keys); reaches the store and not
# the other part; no way out, no port; whole after a crash, a new root key and
# a new key of a part's; a part off leaves its bucket.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
COMPOSE=${COMPOSE:-$ENGINE compose}
export PODMAN_COMPOSE_WARNING_LOGS=false
D=store.example.org
tmp=$(mktemp -d)
t=$tmp/t state=$tmp/t/state/$D
live=$ENGINE
compose() { (cd "$t" && $COMPOSE --project-directory . --env-file "$state/compose.env" "$@"); }
cleanup() {
    if [ "${DRY:-0}" != 1 ]; then
        [ "${KEEP:-0}" != 1 ] || { echo "kept: $t, project $COMPOSE_PROJECT_NAME"; return; }
        [ ! -f "$state/compose.env" ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
    fi
    cd / && { rm -rf -- "$tmp" 2>/dev/null || "$live" unshare rm -rf -- "$tmp"; }
}
if [ "${DRY:-0}" != 1 ]; then project rustfs-test; project_free; fi
on_exit cleanup
mkdir "$t" && tar -C "$root" --exclude=./state --exclude=./.git --exclude=./dist -cf - . | tar -xf - -C "$t"
for p in alpha beta; do
    mkdir "$t/components/$p"
    printf '%s\n' "title=the part $p" "switch=${p^^}" order=50 "stores=$p" \
        "compose_ejabberd=components/$p/compose.yaml" "compose_prosody=components/$p/compose.yaml" "compose_openfire=components/$p/compose.yaml" > "$t/components/$p/component"
    cat > "$t/components/$p/compose.yaml" <<EOF
services:
  $p:
    image: $PYTHON_IMAGE
    command: [python3, -c, "import http.server as h; h.HTTPServer(('', 8000), h.BaseHTTPRequestHandler).serve_forever()"]
    init: true
    env_file: ["state/\${DOMAIN:?}/s3/$p.env"]
    volumes: ["$here/rustfs.py:/rustfs.py:ro,z"]
EOF
    cat > "$t/components/$p/rustfs.yaml" <<EOF
services:
  rustfs: {networks: [s3-$p]}
  $p:
    networks: [s3-$p]
    depends_on: {rustfs: {condition: service_healthy}}
networks:
  s3-$p: {internal: true}
EOF
done
cp -r "$t/components" "$tmp/components"
mk() { make -C "$t" --no-print-directory -s "$@" DOMAIN=$D IP=192.0.2.90 ENGINE="$here/compat/engine" REGISTRY=registry.example.org/im 2>&1; }
line() { grep -qxF -- "$2" "$state/$1"; }
matches() { grep -qE -- "$1" <<<"$out"; }
val() { sed -n "s/^$2=//p" "$state/s3/$1.env"; }
files() { sed -n 's/^COMPOSE_FILE=//p' "$state/compose.env"; }
nothing() { [ ! -e "$state/s3" ] && ! grep -qiE 'rustfs|s3' "$state/compose.env"; }

out=$(mk env); check "without a part that stores there is no word of it" eval 'nothing && ! matches "S3|RustFS"'
for s in 1 0; do out=$(mk env RUSTFS=$s || true); check "RUSTFS=$s is no setting: refused" eval 'matches "RUSTFS is no setting" && nothing'; done
out=$(mk env ALPHA=1); check "a part that stores brings RustFS, and make env says so" eval 'matches "RustFS.*backup" && [[ $(files) == *components/rustfs/compose.yaml:components/alpha/rustfs.yaml* ]] && [[ $(files) != *beta* ]]'
check "by its digest" eval 'grep -qE "^RUSTFS_IMAGE=docker.io/rustfs/rustfs@sha256:[0-9a-f]{64}$" "$state/compose.env"'
check "the part's file has its own key and not the root key" eval '[ "$(val alpha S3_KEY)" = alpha ] && ! grep -q "$(val rustfs RUSTFS_SECRET_KEY)" "$state/s3/alpha.env"'
a=$(val alpha S3_SECRET) r=$(val rustfs RUSTFS_SECRET_KEY)
out=$(mk env BETA=1); b=$(val beta S3_SECRET)
check "a second part: one RustFS, a key of its own, the first's kept" eval '[ "$(files | tr : "\n" | grep -c "^components/rustfs/")" = 1 ] && [ ${#a} = 40 ] && [ ${#b} = 40 ] && [ "$a" != "$b" ] && [ "$(val alpha S3_SECRET)" = "$a" ] &&
    [ "$(val rustfs RUSTFS_SECRET_KEY)" = "$r" ] && line s3/rustfs.env "STORE_KEYS=alpha:$a beta:$b"'
check "the owner's alone" eval '[ "$(cd "$state/s3" && stat -c %a . * | xargs)" = "700 600 600 600" ]'
out=$(cd "$t" && $COMPOSE --env-file "$state/compose.env" config 2>&1) || true
check "compose reads it: no port of the store's, every network of it internal" eval 'out=$(sed -n "/^  rustfs:/,/^  [a-z]/p" <<<"$out"); matches "read_only: true" && ! matches "ports:|published"'
out=$(mk env ALPHA=0); check "a part off: the store stays for the other, without its files" eval '[[ $(files) == *components/rustfs/compose.yaml* ]] && [[ $(files) != *alpha* ]] && line s3/rustfs.env "STORE_KEYS=beta:$b"'
out=$(mk env BETA=0); check "both off: no store runs, their keys stay" eval '! grep -qi rustfs "$state/compose.env" && [ "$(val alpha S3_SECRET)$(val beta S3_SECRET)" = "$a$b" ]'
out=$(mk env ALPHA=1 BETA=1); check "on again: the same keys" line s3/rustfs.env "STORE_KEYS=alpha:$a beta:$b"
# a store elsewhere
printf 'AKIAEXAMPLE\nsecret/of+alpha=\n' > "$tmp/ka"; printf 'AKIABETA\nsecret-of-beta\n' > "$tmp/kb"
far=(S3_ENDPOINT=https://s3.example.com S3_REGION=eu-central-1)
before=$(cat "$state"/s3/*.env "$state/compose.env")
for s in "S3_ENDPOINT=s3.example.com" "S3_ENDPOINT=https://s3.example.com/path" "S3_ENDPOINT=https://s3.example.com" \
    "S3_ENDPOINT=https://s3.example.com ALPHA_S3_BUCKET=a-files" "S3_ENDPOINT=https://s3.example.com ALPHA_S3_BUCKET=A_b ALPHA_S3_KEY_FILE=$tmp/ka" \
    "S3_ENDPOINT=https://s3.example.com ALPHA_S3_BUCKET=a-files ALPHA_S3_KEY_FILE=/dev/null" "ALPHA_S3_BUCKET=a-files" "S3_REGION=a_b"; do
    out=$(mk env $s || true); check "refused, nothing written: ${s//$tmp/}" eval 'matches "make env: .*S3_" && [ "$(cat "$state"/s3/*.env "$state/compose.env")" = "$before" ]'
done
out=$(mk env CLUSTER_ENABLED=1 CLUSTER_NODE=10.0.0.1 SQL_HOST=10.0.0.9 UPLOAD_DIR=/tmp || true); check "a cluster needs a store elsewhere: refused with RustFS" matches 'CLUSTER_ENABLED=yes: the hosts share one store'
out=$(mk env "${far[@]}" ALPHA_S3_BUCKET=files ALPHA_S3_KEY_FILE="$tmp/ka" BETA_S3_BUCKET=files BETA_S3_KEY_FILE="$tmp/kb" || true)
check "two parts in one bucket: refused, nothing written" eval 'matches "the parts alpha and beta are given one bucket, files" && [ "$(cat "$state"/s3/*.env "$state/compose.env")" = "$before" ]'
out=$(mk env "${far[@]}" ALPHA_S3_BUCKET=a-files ALPHA_S3_KEY_FILE="$tmp/ka" BETA_S3_BUCKET=b-files BETA_S3_KEY_FILE="$tmp/kb")
check "a store elsewhere: no RustFS, each part its bucket and key" eval '! grep -qi rustfs "$state/compose.env" && matches "S3 store https://s3.example.com: alpha in a-files, beta in b-files" && line compose.env S3_ENDPOINT=https://s3.example.com &&
    line s3/alpha.env S3_BUCKET=a-files && line s3/alpha.env S3_KEY=AKIAEXAMPLE && line s3/alpha.env "S3_SECRET=secret/of+alpha=" && line s3/alpha.env S3_REGION=eu-central-1 && line s3/beta.env S3_SECRET=secret-of-beta && ! matches "secret.of"'
out=$(mk env); check "kept by the next make env" eval 'line s3/alpha.env S3_KEY=AKIAEXAMPLE && line s3/beta.env S3_BUCKET=b-files && line compose.env S3_REGION=eu-central-1'
rm "$state/unstarted"
out=$(mk env S3_ENDPOINT= || true); check "started: not moved back to RustFS without a word, nothing written" eval 'matches "would be left behind there" && line compose.env S3_ENDPOINT=https://s3.example.com && line s3/alpha.env S3_BUCKET=a-files'
out=$(mk env S3_ENDPOINT= CONVERTED=1); check "with CONVERTED=1 it is" eval 'line s3/alpha.env S3_ENDPOINT=http://rustfs:9000 && [[ $(files) == *rustfs* ]]'
out=$(mk env ALPHA_S3_BUCKET= "${far[@]}" ALPHA_S3_BUCKET=a-files ALPHA_S3_KEY_FILE="$tmp/ka" BETA_S3_BUCKET=b-files BETA_S3_KEY_FILE="$tmp/kb" || true); check "nor from RustFS to elsewhere" matches 'would be left behind there'
if [ "${DRY:-0}" = 1 ]; then [ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"; exit $fail; fi

# --- live: the store and the two parts, no server
rm -r "$state"; mk env ALPHA=1 BETA=1 >/dev/null
export COMPOSE_FILE=components/rustfs/compose.yaml:components/alpha/compose.yaml:components/beta/compose.yaml:components/alpha/rustfs.yaml:components/beta/rustfs.yaml
up() { compose up -d --wait >"$tmp/up" 2>&1 || { tail -n 20 "$tmp/up"; compose logs --tail 20 rustfs; exit 1; }; }
as() { local p=$1; shift; compose exec -T "$p" python3 /rustfs.py "$@" 2>&1 || { [ $? = 1 ] && fail=1; }; }
up
as alpha own; as beta own
as beta keep secret "body of beta"; as alpha keep secret "body of alpha"
as alpha at beta secret; as beta at alpha secret
both() { [ "$(as alpha read secret)" = "200 body of alpha" ] && [ "$(as beta read secret)" = "200 body of beta" ]; }
check "and what each keeps is whole" both
check "nothing was planted in either, by whatever path" eval '[ "$(as beta names)" = secret ] && [ "$(as alpha names | grep -v "\.\.\|^/")" = secret ]'
addr() { "$ENGINE" inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(compose ps -q "$1")"; }
knock() { # knock FROM ADDRESS... PORT
    compose exec -T "$1" python3 -c '
import socket, sys
for a in sys.argv[1:-1]:
    try: socket.create_connection((a, int(sys.argv[-1])), 3).close(); print("open")
    except OSError: pass' "${@:2}" 2>/dev/null | grep open >/dev/null; }
check "alpha reaches the store" knock alpha $(addr rustfs) 9000
check "alpha does not reach beta, nor beta alpha" eval '! knock alpha $(addr beta) 8000 && ! knock beta $(addr alpha) 8000 && knock beta 127.0.0.1 8000'
check "the store's console is off" eval '! knock alpha $(addr rustfs) 9001'
check "the store has no port on the host and no way out" eval '[ -z "$("$ENGINE" port "$(compose ps -q rustfs)")" ] && ! compose exec -T rustfs grep -qE "^[^ 	]+	00000000	0*[1-9A-F]" /proc/net/route'
# (journald, Podman's own way, answers late or with nothing while many containers write)
has_log() { log=$(compose logs rustfs 2>/dev/null) && [ -n "$log" ]; }
check "it has a log" wait_for 60 has_log
check "no key in it" eval '[ -n "$(val alpha S3_SECRET)" ] && ! grep -qF -e "$(val alpha S3_SECRET)" -e "$(val rustfs RUSTFS_SECRET_KEY)" <<<"$log"'
id=$(compose ps -q rustfs); pid=$("$ENGINE" inspect --format '{{.State.Pid}}' "$id")
if [ "$ENGINE" = podman ]; then podman unshare kill -9 "$pid"; else sudo kill -9 "$pid"; fi
sleep 2; check "killed, it is back by itself with all in it" wait_for 60 both
a=$(val alpha S3_SECRET) b=$(val beta S3_SECRET)
sed -i 's/^RUSTFS_SECRET_KEY=.*/RUSTFS_SECRET_KEY=/' "$state/s3/rustfs.env"; rm "$state/s3/alpha.env"; mk env >/dev/null
check "a new root key and a new key for alpha are made, beta's stays" eval '[ -n "$(val rustfs RUSTFS_SECRET_KEY)" ] && [ "$(val alpha S3_SECRET)" != "$a" ] && [ "$(val beta S3_SECRET)" = "$b" ]'
up; check "the store takes them: both read their own" both
out=$(compose exec -T -e S3_SECRET="$a" alpha python3 /rustfs.py read secret 2>&1 || true)
check "alpha's old key opens nothing" matches '^403 '
mk env ALPHA=0 >/dev/null; export COMPOSE_FILE=components/rustfs/compose.yaml:components/beta/compose.yaml:components/beta/rustfs.yaml
compose up -d --wait --remove-orphans >/dev/null 2>&1; as beta at alpha secret | grep -v '^ok' || true
mk env ALPHA=1 >/dev/null; export COMPOSE_FILE=components/rustfs/compose.yaml:components/alpha/compose.yaml:components/beta/compose.yaml:components/alpha/rustfs.yaml:components/beta/rustfs.yaml
up; check "alpha off and on again: its bucket was left as it was" both
[ $fail = 0 ] || compose logs --tail 30 rustfs
[ $fail = 0 ] && echo "all checks pass" || echo "some checks FAILED"
exit $fail
