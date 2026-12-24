#!/usr/bin/env bash
# The Matrix gateway switched off at make env (make test-matrix-off): dry,
# nothing is started. MATRIX_GW=1 is refused and writes nothing; a
# deployment that had it on goes on without it, its signing key kept; the
# gateway's own rigs still get it with MATRIX_GW_TEST=1.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
DOMAIN=matrix-off-$$.test
state=$root/state/$DOMAIN
out=$(mktemp)
trap 'rm -rf "$state" "$out"' EXIT
fail=0
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fail=1; fi; }
menv() { make -C "$root" --no-print-directory -s env DOMAIN="$DOMAIN" IP=127.0.0.1 "$@" >"$out" 2>&1; }
on() { grep -qx MATRIX_GW=1 "$state/settings.env" && grep -q '^COMPOSE_FILE=.*compose.matrix-gw.yaml' "$state/compose.env"; }
off() { ! grep -q '^MATRIX_GW=' "$state/settings.env" && ! grep -q 'compose.matrix-gw.yaml' "$state/compose.env"; }
key() { grep '^EJABBERD_MACRO_MATRIX_KEY=' "$state/secrets.env"; }
unset MATRIX_GW MATRIX_GW_TEST

refused() { ! menv MATRIX_GW=1; }
check "make env MATRIX_GW=1 is refused" refused
check "saying that the gateway is switched off" grep -q 'mod_matrix_gw is switched off' "$out"
check "and nothing is written" [ ! -e "$state/settings.env" ]
MATRIX_GW_TEST=1 menv MATRIX_GW=1 || true
check "the gateway's own rigs still turn it on" on
before=$(key)
check "refused for a deployment that has it, too" refused
check "which is left as it was" on
menv || true
check "a make env that does not name it turns it off" off
check "and says so" grep -q 'goes on without it' "$out"
check "the signing key is kept" [ "$(key)" = "$before" ]
check "MATRIX_GW=0 is no error" menv MATRIX_GW=0
check "and it stays off, without a word" eval 'off && ! grep -q "switched off" "$out"'
exit $fail
