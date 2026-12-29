#!/bin/sh
# Builds the plugin and runs its unit tests in a container:
#   build.sh [OUT]     OUT gets devicepush.jar (default: target/ here)
# M2, a directory, keeps what Maven fetches. CPUS and MEMORY bound the container.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/target}
m2=${M2:-$here/target/m2}
date=${DATE:-$(git -C "$here" log -1 --format=%cs)}
mkdir -p "$out" "$m2"
podman run --rm --cpus "${CPUS:-2}" --memory "${MEMORY:-3g}" \
    -v "$here:/src:ro,z" -v "$m2:/m2:z" -v "$out:/out:z" \
    "$("$here/../../../scripts/upstream.sh" image openfire maven)" \
    sh -eu -c 'mkdir /build; cd /src; cp -r pom.xml plugin.xml src /build; cd /build
        mvn -B -q --no-transfer-progress -Dmaven.repo.local=/m2 -Dplugin.date="$1" package || { cat target/surefire-reports/*.txt 2>/dev/null | head -150; exit 1; }
        for jar in target/*-openfire-plugin-assembly.jar; do name=${jar##*/}; cp "$jar" "/out/${name%-openfire-plugin-assembly.jar}.jar"; done' build "$date"
ls -l "$out"/*.jar
