#!/usr/bin/env bash
# This tree on a real Docker Engine: a virtual machine with Debian 13 and
# Docker from Docker's own packages, as an operator installs them, and a
# test of ours run in it. For a machine that has Podman and /dev/kvm; no
# root, nothing installed: QEMU runs in a container.
#
#   tests/docker.sh up                    the machine, made at the first time (~3 min), started, this tree copied in
#   tests/docker.sh run COMMAND...        up, then COMMAND in the tree there, with ENGINE=docker and the released
#                                         images' names (IMAGE, APUSHD_IMAGE, MUX_IMAGE, TACKYGRAM_IMAGE, WEB_IMAGE):
#                                         tests/docker.sh run tests/switch.sh prosody
#   tests/docker.sh operator [SERVER]     README's commands from an empty machine (tests/docker-operator.sh)
#   tests/docker.sh ssh [COMMAND...]      a shell there; the user op may run docker, and sudo
#   tests/docker.sh reboot                the machine restarted, as a host is; waits until it is back
#   tests/docker.sh down                  stopped; its disk stays
#   tests/docker.sh remove                its disk goes too (the Debian image stays)
#
# RELEASE is the images' tag (the tree's newest release tag); IMAGE and the
# parts' variables, given, go before it. An image that is on no registry is
# taken along from the Podman here when it is named localhost/...
# DOCKER_RIG is where the disks are (~10 GB when all three servers' images
# are in), DOCKER_FROM=debian takes Debian's own docker.io in place of
# Docker's packages (a machine, a DOCKER_RIG, of its own), VM_CPUS (4),
# VM_MEMORY (5120, MB), VM_PORT (8222, ssh, on the loopback).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
RIG=${DOCKER_RIG:-${XDG_CACHE_HOME:-$HOME/.cache}/anotherim-docker-rig}
FROM=${DOCKER_FROM:-docker}
CPUS=${VM_CPUS:-4} MEMORY=${VM_MEMORY:-5120} PORT=${VM_PORT:-8222}
NAME=anotherim-docker-vm-$PORT
QEMU_IMAGE=localhost/anotherim-docker-vm-qemu
CLOUD=https://cloud.debian.org/images/cloud/trixie/latest
BASE=debian-13-genericcloud-amd64.qcow2
mkdir -p "$RIG"
RIG=$(cd "$RIG" && pwd)
say() { echo "--- $*" >&2; }
# (the machine's host key is made anew with its disk: nothing to compare it with)
opts=(-i "$RIG/key" -p "$PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
    -o ConnectTimeout=5 -o ServerAliveInterval=15)
vm() { ssh "${opts[@]}" op@127.0.0.1 "$@"; }
answers() { for _ in $(seq "${1:-180}"); do vm true 2>/dev/null && return 0; sleep 1; done; return 1; }

make_disk() {
    [ -f "$RIG/$BASE" ] || {
        say "Debian's cloud image"
        curl -fsSL -o "$RIG/$BASE.tmp" "$CLOUD/$BASE"
        curl -fsSL "$CLOUD/SHA512SUMS" | sed -n "s/  $BASE\$/  $BASE.tmp/p" | (cd "$RIG" && sha512sum -c - >&2)
        mv "$RIG/$BASE.tmp" "$RIG/$BASE"
    }
    podman image exists "$QEMU_IMAGE" || {
        say "QEMU, in a container image"
        podman build -q --cpu-period 100000 --cpu-quota 400000 -t "$QEMU_IMAGE" - >&2 <<'QEMU'
FROM docker.io/library/debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends qemu-system-x86 qemu-utils cloud-image-utils && rm -rf /var/lib/apt/lists/*
QEMU
    }
    [ -f "$RIG/key" ] || ssh-keygen -q -t ed25519 -N '' -C op -f "$RIG/key"
    cat > "$RIG/user-data" <<USER
#cloud-config
hostname: docker-vm
users:
  - name: op
    groups: [sudo]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    ssh_authorized_keys: ["$(cat "$RIG/key.pub")"]
USER
    echo "instance-id: docker-vm" > "$RIG/meta-data"
    podman run --rm -v "$RIG:/rig" "$QEMU_IMAGE" sh -c "cd /rig && cloud-localds seed.img user-data meta-data &&
        qemu-img create -q -f qcow2 -F qcow2 -b $BASE disk.qcow2 60G"
}

start() {
    podman container exists "$NAME" && podman rm -fv "$NAME" >/dev/null
    podman run -d --name "$NAME" --device /dev/kvm --cpus "$CPUS" --memory "$((MEMORY + 768))m" \
        -p "127.0.0.1:$PORT:2222" -v "$RIG:/rig" "$QEMU_IMAGE" \
        qemu-system-x86_64 -enable-kvm -cpu host -smp "$CPUS" -m "$MEMORY" -display none -serial file:/rig/console.log \
        -drive file=/rig/disk.qcow2,if=virtio,cache=none,discard=unmap -drive file=/rig/seed.img,if=virtio,format=raw,readonly=on \
        -nic user,model=virtio-net-pci,hostfwd=tcp::2222-:22 -device virtio-rng-pci >/dev/null
    answers || { tail -20 "$RIG/console.log" >&2; echo "the machine does not answer" >&2; exit 1; }
}

# Docker, by the steps of docs.docker.com/engine/install/debian
install_docker() {
    say "Docker ($FROM's packages)"
    vm 'cloud-init status --wait >/dev/null || true; sudo sh -euc "
        apt-get update -q
        DEBIAN_FRONTEND=noninteractive apt-get install -yq ca-certificates curl git make openssl python3 ufw iptables"' >/dev/null
    if [ "$FROM" = debian ]; then
        vm 'sudo DEBIAN_FRONTEND=noninteractive apt-get install -yq docker.io docker-cli docker-compose docker-buildx' >/dev/null
    else
        vm 'sudo sh -euc "
            install -m 0755 -d /etc/apt/keyrings
            curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
            chmod a+r /etc/apt/keyrings/docker.asc
            echo \"deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable\" > /etc/apt/sources.list.d/docker.list
            apt-get update -q
            DEBIAN_FRONTEND=noninteractive apt-get install -yq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"' >/dev/null
    fi
    vm 'sudo usermod -aG docker op'
}

# the tree as it lies here, not committed changes too, with its history (tests/update.sh takes an older tree from it)
copy_tree() {
    git -C "$root" bundle create -q - HEAD --tags | vm 'cat > tree.bundle'
    vm 'set -e; mkdir -p tree; cd tree; [ -d .git ] || git init -q
        git fetch -q --force ../tree.bundle "refs/tags/*:refs/tags/*" HEAD:refs/heads/rig
        git checkout -q --force --detach rig; git clean -fdq
        git config user.name test; git config user.email test@localhost'
    (cd "$root" && git ls-files -z -d | xargs -0r printf '%s\n') | vm 'cd tree && xargs -r rm -f'
    (cd "$root" && git ls-files -z -m -o --exclude-standard | while IFS= read -r -d '' f; do [ ! -e "$f" ] || printf '%s\0' "$f"; done |
        tar --null -T - -cf -) | vm 'cd tree && tar -xf - && git add -A'
}

up() {
    if ! podman container inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null | grep -x true >/dev/null; then
        [ -f "$RIG/disk.qcow2" ] || make_disk
        say "the machine: $CPUS CPUs, $MEMORY MB"
        start
    fi
    answers 60
    vm 'command -v docker >/dev/null' || install_docker
    copy_tree
    vm 'echo "Docker $(docker version -f "{{.Server.Version}}"), Compose $(docker compose version --short), $(. /etc/os-release; echo "$PRETTY_NAME"), $(uname -r)"'
}

REGISTRY=${REGISTRY:-dev.another.im/another-im}
RELEASE=${RELEASE:-$(git -C "$root" describe --tags --abbrev=0 --match '20[0-9][0-9].[1-9]' --match '20[0-9][0-9].[1-9][0-9]' --match '[0-9][0-9][0-9][0-9].[0-9][0-9]-[0-9]*' --match '[0-9][0-9][0-9][0-9][0-9][0-9].[0-9]*')}
default() { sed -n "s|^$1 ?= \$(REGISTRY)|$REGISTRY|p" "$root/Makefile"; }
# take IMAGE: there already, or taken along from here (localhost/...), or pulled without a login as an operator does
take() {
    ! vm "docker image inspect $1 >/dev/null 2>&1" || return 0
    say "image $1"
    case $1 in
        localhost/*) podman save "$1" | vm 'docker load -q' >&2 ;;
        *) vm "docker pull -q $1" >&2 ;;
    esac
}
run() {
    local name= vars= v i
    case " $* " in *prosody*) name=-prosody ;; *openfire*) name=-openfire ;; esac
    IMAGE=${IMAGE:-$REGISTRY/anotherim-server$name:$RELEASE}
    for v in IMAGE APUSHD_IMAGE MUX_IMAGE TACKYGRAM_IMAGE WEB_IMAGE S3UPLOADS_IMAGE OLD_IMAGE; do
        i=${!v:-}
        [ -n "$i" ] || case $v in
            OLD_IMAGE|S3UPLOADS_IMAGE) continue ;;      # only where named
            WEB_IMAGE) i=$REGISTRY/$(sed -n "s/^image_default=//p" "$root/components/web/component") ;;
            *) i=$(default $v) ;;
        esac
        [ -n "$i" ] || continue
        take "$i"
        vars="$vars $v=$(printf %q "$i")"
    done
    for v in OLD_TREE OLD_PARTS SETTINGS KEEP LANE DOMAIN COMPOSE_PROJECT_NAME; do
        [ -z "${!v:-}" ] || vars="$vars $v=$(printf %q "${!v}")"
    done
    vm "cd tree && env ENGINE=docker$vars $(printf '%q ' "$@")"
}

reboot() {
    local was now _; was=$(vm cat /proc/sys/kernel/random/boot_id); vm sudo systemctl reboot || true
    for _ in $(seq 180); do sleep 1; now=$(vm cat /proc/sys/kernel/random/boot_id 2>/dev/null) && [ "$now" != "$was" ] && return 0; done
    echo "the machine did not come back" >&2; return 1
}

case ${1:-} in
    up) up ;;
    run) shift; [ $# -gt 0 ] || { sed -n '2,30p' "$0"; exit 2; }; up; run "$@" ;;
    operator) up; rc=0; s=${2:-ejabberd}
        run tests/docker-operator.sh "$s" first || rc=1
        reboot; run tests/docker-operator.sh "$s" after || rc=1
        exit $rc ;;
    ssh) shift; vm "$@" ;;
    reboot) reboot ;;
    down) vm sudo systemctl poweroff 2>/dev/null || true; for _ in $(seq 60); do podman container inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null | grep -x true >/dev/null || break; sleep 1; done
        podman rm -fv "$NAME" >/dev/null ;;
    remove) podman rm -fv "$NAME" >/dev/null 2>&1 || true; rm -f "$RIG/disk.qcow2" "$RIG/seed.img" "$RIG/user-data" "$RIG/meta-data" ;;
    *) sed -n '2,30p' "$0"; exit 2 ;;
esac
