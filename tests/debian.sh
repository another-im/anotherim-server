#!/usr/bin/env bash
# The dry tests on a bare Debian, as an operator has it: dash is /bin/sh there and mawk is awk, and there is nothing
# but what the README asks for (git, make, openssl). On a machine whose /bin/sh is bash they do not see what dash does
# otherwise: its echo makes a line's end of \n. The tests of the second list read YAML with python3, which is added for
# them; no script an operator runs calls it. (Not here: component, sso-env, ntfy,
# rustfs, mux and deltagram, which need a real compose: `tests/docker.sh run tests/component.sh` and so on, on the same Debian.) Needs Podman or Docker, the internet for the image, ~10 min.
#
#   tests/debian.sh [TEST...]      `make test-debian [TESTS="compat rooms"]`; the log of a red one is shown
#   DEBIAN=debian:trixie-slim      another release, or Ubuntu's image
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
ENGINE=${ENGINE:-podman} DEBIAN=${DEBIAN:-docker.io/library/debian:trixie-slim}
bare="tools old-names compat check offered upstream out-of-standard migrate-config migrate-rooms"
python="domains rooms"
I=localhost/anotherim-test-debian
image() {   # image NAME PACKAGE...
    local n=$1; shift
    printf 'FROM %s\nRUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends %s && rm -rf /var/lib/apt/lists/*\n' "$DEBIAN" "$*" |
        "$ENGINE" build -q -t "$I:$n" - >/dev/null
}
image bare git make openssl ca-certificates
image python git make openssl ca-certificates python3 python3-yaml curl procps
"$ENGINE" run --rm --network none "$I:bare" sh -c 'echo "/bin/sh is $(readlink -f /bin/sh), awk is $(readlink -f /usr/bin/awk), $(sed -n "s/^PRETTY_NAME=//p" /etc/os-release)"'
fail=0 tmp=$(mktemp -d)
mkdir "$tmp/logs"
trap '[ $fail = 0 ] && rm -rf -- "$tmp"' EXIT
# the tree as it lies here, with its history, from which some tests take older trees
git clone -q --no-hardlinks "$root" "$tmp/tree"
(cd "$root" && git ls-files -z -c -o --exclude-standard | while IFS= read -r -d '' f; do [ ! -e "$f" ] || printf '%s\0' "$f"; done | tar --null -T - -cf -) | tar -xf - -C "$tmp/tree"
logs=$tmp/logs
for t in ${*:-$bare $python}; do
    case " $bare " in *" $t "*) i=bare ;; *) i=python ;; esac
    rc=0; "$ENGINE" run --rm --network none -v "$tmp/tree:/src:ro,z" -w / "$I:$i" bash -c \
        'cp -r /src /tree; cd /tree; git config --global safe.directory "*"
         export ENGINE=/tree/tests/compat/engine; exec bash "tests/$1.sh"' - "$t" > "$logs/$t" 2>&1 || rc=$?
    if [ $rc = 0 ]; then echo "ok    $t on Debian ($i): $(grep -c '^ok' "$logs/$t") checks"
    else fail=1; echo "FAIL  $t on Debian ($i), its log is $logs/$t"; grep -A3 '^FAIL' "$logs/$t" || tail -n 5 "$logs/$t"; fi
done
exit $fail
