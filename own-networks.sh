#!/bin/sh
# The networks this container is connected to itself, on one line, as
# NETWORK/BITS words (IPv6 ones as eight groups of four digits). Part of the
# three servers' images; their entry points hand it to the server, for which
# no address in them is ever one of REGISTRATION_LAN.
#
# Why: where the engine hides the clients' addresses (rootless Podman, Docker
# for IPv6 clients of an IPv4 network, a proxy on the host), everybody in the
# world arrives from an address of such a network. A client whose address is
# its own never does.
#
# Read from the kernel's routes (PROC, for tests: /proc/net). What cannot be
# read is taken for the worst: every address, so that nobody counts. The entry
# points do the same where this script fails.
set -u
proc=${PROC:-/proc/net}
bits() {    # bits HEX: how many are set
    n=0 v=$((0x$1))
    while [ "$v" -gt 0 ]; do n=$((n + (v & 1))) v=$((v >> 1)); done
    echo "$n"
}
own=
if [ -r "$proc/route" ]; then
    # Iface Destination Gateway Flags RefCnt Use Metric Mask ...: the addresses in hex, their last byte first
    while read -r _ to gateway _ _ _ _ mask _; do
        [ "$gateway" = 00000000 ] || continue
        d=${to#??????} c=${to#????} b=${to#??} a=$to
        own="$own $((0x$d)).$((0x${c%??})).$((0x${b%????})).$((0x${a%??????}))/$(bits "$mask")"
    done < "$proc/route"
else
    own="$own 0.0.0.0/0"
fi
if [ -r "$proc/ipv6_route" ]; then
    # destination, its length in hex, source, its length, the gateway, metric, references, use, flags, interface
    while read -r to length _ _ gateway _ _ _ _ dev; do
        [ "$gateway" = 00000000000000000000000000000000 ] && [ "$dev" != lo ] || continue
        case $to in ff*) continue ;; esac
        own="$own $(echo "$to" | sed 's/..../&:/g; s/:$//')/$((0x$length))"
    done < "$proc/ipv6_route"
elif [ -e /proc/sys/net/ipv6 ] || [ -n "${PROC:-}" ]; then
    own="$own ::/0"
fi
# nothing found is nothing known (every address, as above)
echo "$([ -n "$own" ] && echo "${own# }" || echo "0.0.0.0/0 ::/0")"
