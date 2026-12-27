# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# The telephone's part of make env (WITH_SIP=yes), read by scripts/env.sh. docs/sip.md.
#
#   state/<domain>/sip/           0755
#     env          0600, rewritten: the component's name and secret, the
#                  operator's trunk with its password, the sound's address
#                  and ports; every other KEY=value line added by hand kept
#     table/people 0644, the operator's: who has which number and may call
#                  where. Made once with an example that allows nobody, never
#                  written again; FreeSWITCH reads a changed one by itself
#     table/ca.pem the operator's own: a CA its certificate is signed by
#
# SIP_TRUNK (host[:port]), SIP_USER, SIP_PASSWORD or SIP_PASSWORD_FILE,
# SIP_TRANSPORT (tls), ENABLE_SIP_SRTP (no), SIP_FROM (none),
# ENABLE_SIP_FOLLOW (no; yes with a rootless engine), SIP_CALLER (pai), SIP_DIAL (+) and SIP_RTP_PORTS (30400-30499) are kept;
# SIP_IP is the environment's, else IP. WITH_SIP=no keeps all of it.
# (the range is below 32768: from there on Linux gives ports to any program's
# connections, and one in use by chance would keep the gateway from starting)

sip_check() {
    sip_trunk=$(keep sip/env SIP_TRUNK '') sip_user=$(keep sip/env SIP_USER '') sip_transport=$(keep sip/env SIP_TRANSPORT tls)
    sip_srtp=$(keep sip/env ENABLE_SIP_SRTP 0 SIP_SRTP) sip_from=$(keep sip/env SIP_FROM '' | tr ',' ' ')
    sip_caller=$(keep sip/env SIP_CALLER pai) sip_dial=$(keep sip/env SIP_DIAL +) sip_ports=$(keep sip/env SIP_RTP_PORTS 30400-30499)
    sip_ip=${SIP_IP:-$IP}
    # A rootless engine shows an inner address in place of the sender's, and what
    # is sent from a published port first, before anything came in there, is lost:
    # the operator's sound has to be followed to where it comes from.
    sip_rootless=; case $("$ENGINE" info --format '{{.Host.Security.Rootless}}' 2>/dev/null || "$ENGINE" info --format '{{.SecurityOptions}}' 2>/dev/null || :) in true|*rootless*) sip_rootless=1 ;; esac
    sip_follow=$(keep sip/env ENABLE_SIP_FOLLOW "${sip_rootless:-0}" SIP_FOLLOW)
    if [ -n "${SIP_PASSWORD_FILE:-}" ]; then
        [ -f "$SIP_PASSWORD_FILE" ] && [ -r "$SIP_PASSWORD_FILE" ] || die "SIP_PASSWORD_FILE=$SIP_PASSWORD_FILE: no such readable file"
        sip_password=$(cat "$SIP_PASSWORD_FILE")
    else
        sip_password=$(keep sip/env SIP_PASSWORD '')
    fi
    case $sip_trunk in *[!A-Za-z0-9.:_\[\]-]*|:*) die "SIP_TRUNK is the operator's host[:port], not '$sip_trunk'" ;; esac
    case $sip_user in *[!A-Za-z0-9.+_~-]*) die "SIP_USER is the account's name at the operator (letters, digits and . + _ ~ -), not '$sip_user'" ;; esac
    # (compose and FreeSWITCH each give a $, a quote, a backslash and a blank a meaning)
    case $sip_password in *[!!-~]*|*'$'*|*'"'*|*"'"*|*'\'*|*'`'*) die "SIP_PASSWORD has a blank, a quote, a backslash or a \$ in it, which cannot be passed on: ask the operator for another" ;; esac
    case $sip_transport in tls|tcp|udp) ;; *) die "SIP_TRANSPORT is tls, tcp or udp, not '$sip_transport'" ;; esac
    case $sip_srtp in 0|1) ;; *) die "ENABLE_SIP_SRTP is yes or no, not '$sip_srtp'" ;; esac
    case $sip_follow in 0|1) ;; *) die "ENABLE_SIP_FOLLOW is yes or no, not '$sip_follow'" ;; esac
    case $sip_caller in pai|from) ;; *) die "SIP_CALLER is pai or from, not '$sip_caller'" ;; esac
    case $sip_dial in +|00|'') ;; *) die "SIP_DIAL is +, 00 or empty, not '$sip_dial'" ;; esac
    case $sip_from in *[!0-9a-fA-F.:/\ ]*) die "SIP_FROM is addresses (203.0.113.7 or 203.0.113.0/24), not '$sip_from'" ;; esac
    for sip_a in $sip_from; do case $sip_a in 0.*|::|::/*|*/0) die "SIP_FROM=$sip_a would let everybody ring your people: name the company's own addresses" ;; esac; done
    echo "$sip_ip" | grep -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' || die "SIP_IP is an IPv4 address, not '$sip_ip'"
    echo "$sip_ports" | grep -qE '^[1-9][0-9]*-[1-9][0-9]*$' || die "SIP_RTP_PORTS is a range, min-max, not '$sip_ports'"
    sip_lo=${sip_ports%-*} sip_hi=${sip_ports#*-}
    [ $((sip_lo + 3)) -le "$sip_hi" ] && [ "$sip_hi" -le 65535 ] || die "SIP_RTP_PORTS is a range, min-max, of 4 ports at least, not '$sip_ports'"
    sip_clash=$(taken udp | while read -r r what; do
        [ "$what" != "the telephone calls' sound" ] || continue
        [ "$sip_hi" -lt "${r%-*}" ] || [ "$sip_lo" -gt "${r#*-}" ] || { echo "$what"; break; }
    done)
    [ -z "$sip_clash" ] || die "SIP_RTP_PORTS=$sip_ports overlaps $sip_clash, on UDP: give the telephone another range, such as the default 30400-30499"
}

sip_compose() {   # compose.env's lines
    echo "WITH_SIP=1"
    echo "SIP_RTP_PORTS=$sip_ports"
}

sip_write() {
    dir=$state/sip
    ca_dir; mkdir -p "$dir/table"
    chmod 0755 "$dir" "$dir/table"
    own=$(echo SIP_DOMAIN XMPP_DOMAIN COMPONENT_SECRET XMPP_SERVER XMPP_PORT SIP_TRUNK SIP_USER SIP_PASSWORD SIP_TRANSPORT SIP_SRTP \
        SIP_FROM SIP_FOLLOW SIP_CALLER SIP_DIAL SIP_IP SIP_RTP_PORTS)
    (umask 077; { printf '%s\n' '# make env: the telephone (rewritten by every make env WITH_SIP=yes; other' \
        '# KEY=value lines added by hand are kept, after these)' \
        "SIP_DOMAIN=sip.$DOMAIN" "XMPP_DOMAIN=$DOMAIN" "COMPONENT_SECRET=$secret_sip" \
        "XMPP_SERVER=$([ "$mode" = cluster ] && echo nodes || echo "$SERVER")" "XMPP_PORT=$(sget component_port || cget sip component_port)" \
        "SIP_TRUNK=$sip_trunk" "SIP_USER=$sip_user" "SIP_PASSWORD=$sip_password" "SIP_TRANSPORT=$sip_transport" "SIP_SRTP=$sip_srtp" \
        "SIP_FROM=$sip_from" "SIP_FOLLOW=$sip_follow" "SIP_CALLER=$sip_caller" "SIP_DIAL=$sip_dial" "SIP_IP=$sip_ip" "SIP_RTP_PORTS=$sip_ports"
        [ ! -f "$dir/env" ] || grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$dir/env" | while IFS= read -r l; do
            case " $own " in *" ${l%%=*} "*) ;; *) printf '%s\n' "$l" ;; esac
        done; } > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    [ -e "$dir/table/people" ] || printf '%s\n' \
        '# Who may use the telephone (docs/sip.md). Nobody is here yet.' \
        '# One line a person, five words. A change counts within seconds.' \
        '#' \
        '# address            its number      may call      calls at once   minutes a day' \
        "#alice@$DOMAIN  +37251234567  +372,+371  1  60" > "$dir/table/people"
    chmod 0644 "$dir/table/people"
    sip_n=$(grep -cE '^[[:space:]]*[^#[:space:]]' "$dir/table/people" || true)
    echo "make env: the telephone: sip.$DOMAIN, sound on udp $sip_ports at $sip_ip; $([ -n "$sip_trunk" ] && echo "operator $sip_trunk by $sip_transport" || echo "no operator yet: make env ... SIP_TRUNK= SIP_USER= SIP_PASSWORD_FILE="); $sip_n in state/$DOMAIN/sip/table/people may use it" >&2
    [ "$sip_follow" = 0 ] || echo "make env: the telephone: the company's sound is taken from wherever it comes (ENABLE_SIP_FOLLOW=yes$([ -z "$sip_rootless" ] || echo ", needed with a rootless engine")): docs/sip.md says what one gives up by it" >&2
    [ -z "$sip_rootless" ] || [ "$sip_follow" = 1 ] || echo "make env: the telephone: ENABLE_SIP_FOLLOW=no with a rootless engine: calls will have no sound" >&2
    echo "make env: the telephone: EMERGENCY NUMBERS (112, 911 ...) DO NOT WORK through it. Tell your people" >&2
}
