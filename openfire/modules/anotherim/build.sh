#!/bin/sh
# Builds the plugin and runs its unit tests in a container:
#   build.sh [OUT]     OUT gets anotherim.jar (default: target/ here)
# M2 is a Maven repository with Openfire's own artifacts of the pinned commit
# (xmppserver, plugins), which no public repository has; the image's build
# makes one. CPUS and MEMORY bound the container.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/target}
: "${M2:?M2: a Maven repository with Openfire's artifacts}"
version=${VERSION:-0.2.0} date=${DATE:-$(git -C "$here" log -1 --format=%cs)}
mkdir -p "$out"
podman run --rm --cpus "${CPUS:-2}" --memory "${MEMORY:-3g}" \
    -v "$here:/src:ro,z" -v "$M2:/m2:z" -v "$out:/out:z" \
    "$("$here/../../../scripts/upstream.sh" image openfire maven)" \
    sh -eu -c 'cp -r /src /build; cd /build; rm -rf target
        mvn -B -q --no-transfer-progress -Dmaven.repo.local=/m2 -Drevision="$1" -Dplugin.date="$2" package || { cat target/surefire-reports/*.txt 2>/dev/null | head -150; exit 1; }
        cp target/anotherim-openfire-plugin-assembly.jar /out/anotherim.jar' build "$version" "$date"
ls -l "$out/anotherim.jar"
