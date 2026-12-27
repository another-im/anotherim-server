#!/usr/bin/env bash
# UPLOAD_STORE=s3 on a cluster of three ejabberd nodes over one directory of uploads
# and a store outside: sent through one node, read, counted and deleted through
# another at once; older files stay until the command; a node killed while a
# file comes in, while files are copied and while they are made hollow, and
# nothing is lost; the store away; a node that comes back, and one whose
# directory is empty, delete nothing.
#
#   tests/uploads-s3-cluster.sh [IMAGE]     APUSHD_IMAGE, S3UPLOADS_IMAGE; KEEP=1 leaves the rig running
#
# All on one host, the directory a volume: what NFS does between hosts is not tried. ~4 min.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
DOMAIN=s3-cluster.test
. "$here/cluster-rig.sh"
: "${S3UPLOADS_IMAGE:?}"
export S3UPLOADS_IMAGE RUSTFS_IMAGE=${RUSTFS_IMAGE:-$(sed -n 's/^RUSTFS_IMAGE ?= //p' "$root/Makefile")}
on_exit rig_cleanup
service=upload.$DOMAIN
show() { sed 's/^/      /' <<<"$out"; }
files() { "$ENGINE" run --rm -i --network "$net" --cpus 1 -v "$here/uploads-s3.py:/s3.py:ro,z" -v "$here/xmpp-client.py:/c.py:ro,z" "$PYTHON_IMAGE" python3 /s3.py "$@"; }
send() { local n=$1 u=$2; shift 2; files put $service "$u@$DOMAIN" "secret-$u" "ejabberd$n:5223" "${BASE:-http://s3uploads$n:5445}" "$@"; }
get() { out=$(files get "http://s3uploads$1:5445"); show; }
right() { [ "$(grep -c ' 200 right$' <<<"$out")" = "$1" ] && [ "$(wc -l <<<"$out")" = "$1" ]; }
used() { on "$1" account_quota_get "$2" $DOMAIN | grep -o '"used":[0-9]*' | head -1 | cut -d: -f2; }
s3() { local n=$1; shift; "$ENGINE" exec "$COMPOSE_PROJECT_NAME-s3uploads$n-1" /s3uploads "$@"; }
says() { out=$(s3 "$1" status 2>&1 || true); grep -q -- "$2" <<<"$out"; }
objects() { compose exec -T store sh -c 'find /data/chat -name xl.meta | wc -l'; }

# --- what make env writes for a node of a cluster
mkdir -p "$work/up"
printf '%s\n' rigkey rigsecretrigsecret > "$work/key"
s3set=(UPLOAD_STORE=s3 S3_ENDPOINT=http://store:9000 UPLOAD_S3_BUCKET=chat UPLOAD_S3_KEY_FILE="$work/key" S3UPLOADS_IMAGE="$S3UPLOADS_IMAGE")
D=dry-$DOMAIN
out=$(make -C "$root" --no-print-directory -s env DOMAIN=$D IP=$IP CLUSTER_ENABLED=1 CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 SQL_PASSWORD=abc UPLOAD_DIR="$work/up" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" UPLOAD_STORE=s3 2>&1 || true)
check "CLUSTER_ENABLED=1 without a store outside is refused" grep -q "S3_ENDPOINT names one" <<<"$out"
make -C "$root" --no-print-directory -s env DOMAIN=$D IP=$IP CLUSTER_ENABLED=1 CLUSTER_NODE=10.0.0.2 CLUSTER_SEED=10.0.0.1 SQL_HOST=10.0.0.1 SQL_PASSWORD=abc UPLOAD_DIR="$work/up" IMAGE="$IMAGE" APUSHD_IMAGE="$APUSHD_IMAGE" "${s3set[@]}" >/dev/null 2>&1
out=$(cd "$root" && COMPOSE_FILE=$(sed -n 's/^COMPOSE_FILE=//p' "state/$D/compose.env") COMPOSE_PROJECT_NAME=dry $COMPOSE --env-file "state/$D/compose.env" config 2>/dev/null || true)
check "with one, the program is beside every node, over UPLOAD_DIR, and no RustFS" eval 'grep -q "^  s3uploads:" <<<"$out" && [ "$(grep -c "source: $work/up$" <<<"$out")" = 2 ] && ! grep -q "^  rustfs:" <<<"$out"'
local_() { out=$(make -C "$root" --no-print-directory -s env DOMAIN=$D IP=$IP UPLOAD_STORE=local 2>&1) && rc=0 || rc=$?; show; }
"$ENGINE" run --rm -v "$work/up:/u:z" "$PYTHON_IMAGE" python3 -c '
import os
for name, mark in ("whole", b"x" * 48), ("hollow", b"\0hollow, in S3\0\1" + b"m" * 32):
    os.makedirs("/u/a/" + name); f = open("/u/a/" + name + "/f", "wb"); f.write(b"x" * 4096 + mark); f.truncate(100000); f.close()
os.mkdir("/u/.s3uploads"); open("/u/.s3uploads/state", "w").write("{\"ID\": \"x\"}"); open("/u/.s3uploads/older", "w")
os.system("chown -R 9000:9000 /u; chmod 700 /u/.s3uploads")'
start_() { out=$(cd "$root" && DOMAIN=$D ENGINE=$ENGINE COMPOSE_PROJECT_NAME=dry scripts/up.sh 2>&1) && rc=0 || rc=$?; show; }
start_; check "make up's look, with s3: it goes on" [ $rc = 0 ]
before=$(cat "$root/state/$D/compose.env"); local_
check "UPLOAD_STORE=local with one hollow file in UPLOAD_DIR: refused, and nothing written" eval '[ $rc != 0 ] && grep -q "the content of 1 files is in the S3 store alone" <<<"$out" && [ "$before" = "$(cat "$root/state/$D/compose.env")" ]'
cp -r "$root/state/$D" "$work/kept"; rm -r "$root/state/$D/s3uploads"        # as a host that never had s3
sed -i '/^UPLOAD_STORE=/d; /^COMPOSE_FILE=/s/:components[^:]*//g' "$root/state/$D/compose.env"; start_
check "a host without s3 over that directory: make up stops" eval '[ $rc != 0 ] && grep -q "nodes share is in use with UPLOAD_STORE=s3" <<<"$out"'
rm -rf "$root/state/$D"; mv "$work/kept" "$root/state/$D"
"$ENGINE" run --rm -v "$work/up:/u:z" "$PYTHON_IMAGE" rm -r /u/a/hollow; local_
check "... with none left it is taken" eval '[ $rc = 0 ] && ! grep -q s3uploads "$root/state/$D/compose.env"'
start_; check "... and make up ends it: nothing is left there but that it did" eval '[ $rc = 0 ] && [ ! -e "$root/state/$D/s3uploads/up" ] && [ "$("$ENGINE" run --rm -v "$work/up:/u:z" "$PYTHON_IMAGE" ls -A /u | grep s3)" = .s3uploads-ended ]'
: > "$root/state/$D/s3uploads/up"; start_; check "... on the next host too" eval '[ $rc = 0 ] && [ ! -e "$root/state/$D/s3uploads/up" ]'
rm -rf "$root/state/$D"

# --- the nodes, first without a store
# each host by a make env of its own: the programs of nodes 2 and 3 have the settings of a second one, made from nothing
rig_env "${s3set[@]}"
mkdir -p "$work/two/s3" "$work/two/s3uploads"; cp "$state/s3/upload.env" "$work/two/s3/"; cp "$state/s3uploads/env" "$work/two/s3uploads/"
rm -rf "$state" 2>/dev/null || "$ENGINE" unshare rm -rf "$state"; rig_env "${s3set[@]}"
export STATE2=$work/two
export COMPOSE_FILE=$COMPOSE_FILE:$here/compose.uploads-s3-cluster.yaml
compose up -d postgres ejabberd1 ejabberd2 ejabberd3 store >"$work/up.log" 2>&1 || { tail -20 "$work/up.log"; exit 1; }
for n in 1 2 3; do started $n || { compose logs --tail 30 ejabberd$n; exit 1; }; done
wait_for 120 all_three || true
check "the three nodes list each other" all_three
accounts ann bob carl >/dev/null
BASE=http://ejabberd1:5445 send 1 ann old1.png:900000:image/png old2.bin:200000:a/b > "$work/old"
compose up -d s3uploads1 s3uploads2 s3uploads3 >"$work/up.log" 2>&1 || { tail -20 "$work/up.log"; exit 1; }
wait_for 60 says 2 "^2 of them are from before" || true; show
check "files from before stay on the disk, and each node says so" eval 'says 1 "^2 of them are from before" && says 3 "^2 of them are from before"'

send 1 ann new1.png:1500000:image/png > "$work/new"
get 2 < "$work/new"; check "sent through node 1, read through node 2 at once" right 1
check "and counted alike on every node" [ "$(used 1 ann)/$(used 2 ann)/$(used 3 ann)" = 2600000/2600000/2600000 ]
wait_for 60 says 3 "^1 files are in the store and hollow" || true; show
check "it is hollow; those from before are not" eval 'says 3 "^1 files are in the store and hollow" && says 3 "^2 of them are from before"'
cat "$work/old" "$work/new" > "$work/all"
for n in 1 2 3; do get $n < "$work/all"; check "node $n gives out all of them" right 3; done
check "and the count is as before" [ "$(used 1 ann)/$(used 2 ann)/$(used 3 ann)" = 2600000/2600000/2600000 ]
out=$(files get http://ejabberd3:5445 < "$work/all"); show
check "a node that was made without s3 (its guard): the hollow one is 503, whole ones are right" eval 'grep -q "^new1.png 503" <<<"$out" && [ "$(grep -c " 200 right$" <<<"$out")" = 2 ]'
out=$(files get http://ejabberd2:5445 < "$work/new"); check "no node gives out a hollow file itself" grep -q " 503 " <<<"$out"

send 2 bob del.bin:700000:a/b > "$work/del"
wait_for 60 says 1 "^2 files are in the store and hollow" || true
out=$(files delete $service "bob@$DOMAIN" secret-bob ejabberd3:5223 "$(cut -d' ' -f2 "$work/del")"); show
get 1 < "$work/del"; check "deleted through node 3, gone on node 1 at once, its room free on all" eval 'grep -q " 404 " <<<"$out" && [ "$(used 1 bob)/$(used 2 bob)/$(used 3 bob)" = 0/0/0 ]'

# --- a node dies
kill_one() { "$ENGINE" kill -s KILL "$COMPOSE_PROJECT_NAME-s3uploads$1-1" "$(box "$1")" >/dev/null; }
start() { local s; for s; do "$ENGINE" start "$COMPOSE_PROJECT_NAME-$s-1" >/dev/null; done; }     # (compose start leaves out what depends on another)
back() { start "ejabberd$1" "s3uploads$1"; started "$1"; wait_for 120 all_three || true; }
(send 3 carl big.bin:100000000:a/b > "$work/big" 2>"$work/big.err" || true) & p=$!
sleep 2.5; kill_one 3; wait $p || true
echo "      during an upload: $(wc -l < "$work/big") taken; $(cat "$work/big.err" | tail -1 | cut -c1-100)"
check "node 3 killed during an upload: what was not acknowledged is no file, or a whole one" eval '[ -s "$work/big" ] || says 1 "^0 wait\|wait to be copied"'
list=(); for i in $(seq 40); do list+=("m$i.png:$((300000 + i * 1000)):image/png"); done
send 1 ann "${list[@]}" > "$work/many"; "$ENGINE" kill -s KILL "$COMPOSE_PROJECT_NAME-s3uploads1-1" >/dev/null    # while they are copied
check "forty sent, node 1's program killed while it copies" [ "$(wc -l < "$work/many")" = 40 ]
get 2 < "$work/many"; check "all are there through node 2" right 40
for _ in $(seq 60); do says 2 "^\([5-9]\|[1-3][0-9]\) files are in the store" && break; sleep 0.3; done; show
"$ENGINE" kill -s KILL "$COMPOSE_PROJECT_NAME-s3uploads2-1" >/dev/null       # while they are made hollow
start s3uploads1 s3uploads2; back 3
get 1 < "$work/many"; check "node 2's program killed while it makes them hollow: all are right" right 40
# (the ones whose copy died with node 1 are found by a round once they are a quarter of an hour old)
out=$(s3 3 status || true); show

# --- the store away, and nodes with an old view
compose stop store >/dev/null 2>&1
send 2 ann away.png:400000:image/png > "$work/away"
get 3 < "$work/away"; check "the store away: a file sent through node 2 is read through node 3" right 1
get 1 < "$work/new"; check "a hollow one is 503" grep -q " 503 " <<<"$out"
start store; sleep 10
n=$(objects)
stop_node 3; compose stop s3uploads3 >/dev/null 2>&1
files delete $service "ann@$DOMAIN" secret-ann ejabberd1:5223 "$(cut -d' ' -f2 "$work/new")" >/dev/null
send 1 ann later.png:500000:image/png > "$work/later"; sleep 25
back 3; sleep 15
get 3 < "$work/later"; check "a node that was away knows what came meanwhile" right 1
get 3 < "$work/many"; check "and has deleted nothing" right 40
# node 3 with an empty directory in place of the shared one
"$ENGINE" run --rm -d --name "$COMPOSE_PROJECT_NAME-lost" --network "$net" --env-file "$state/s3/upload.env" --env-file "$state/s3uploads/env" \
    -e UPLOADS_BACKEND=http://ejabberd3:5445 -e UPLOADS_GONE=1s -e UPLOADS_ROUND=1s --tmpfs /uploads:mode=1777 --tmpfs /tmp:mode=1777 "$S3UPLOADS_IMAGE" >/dev/null
n=$(objects); sleep 10
out=$("$ENGINE" exec "$COMPOSE_PROJECT_NAME-lost" /s3uploads status 2>&1 || true); show
check "a node whose directory is not mounted says so, and deletes nothing" eval 'grep -q "^WRONG: .*does not know" <<<"$out" && [ "$(objects)" -ge "$n" ]'
"$ENGINE" rm -fv "$COMPOSE_PROJECT_NAME-lost" >/dev/null

out=$(s3 2 to-s3 100 2>&1 || true); show
check "to-s3 on any node moves those from before" grep -q "^done: 2 files" <<<"$out"
cat "$work/old" "$work/many" "$work/later" "$work/away" > "$work/rest"
get 3 < "$work/rest"; check "at the end everything is right" right 44
check "three nodes, one count" eval '[ "$(used 1 ann)" = "$(used 2 ann)" ] && [ "$(used 2 ann)" = "$(used 3 ann)" ]'
exit $fail
