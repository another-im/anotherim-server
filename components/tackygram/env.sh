# The Telegram gateway's part of make env (WITH_TELEGRAM=yes), read by scripts/env.sh.
#
#   state/<domain>/tackygram/   0700
#     env   0600, rewritten: the gateway's domain, its component secret,
#           TELEGRAM_API_ID, TELEGRAM_API_HASH, the calls' settings and its HTTPS
#           listener's (TELEGRAM_HTTPS_PORT, 5444), its plain loopback
#           listener off (TACKYGRAM_HTTP_LISTEN), which nothing here uses; ENABLE_TELEGRAM_TEST=yes (Telegram's
#           test servers, for an interop stand's test accounts) when set,
#           and every other KEY=value line added by hand kept as it is
#     key   the master key, made once, 0400 owned by the container's user
#
# TELEGRAM_API_ID and TELEGRAM_API_HASH not given: the pair in the file `api`
# beside this one, marked in env by a comment with its checksum, so that the
# next make env takes a changed file's; a pair of the operator's own is kept.
# TELEGRAM_CALL_PORTS (default 50300-50399), TELEGRAM_CALL_STUN, ENABLE_TELEGRAM_TEST and TELEGRAM_HTTPS_PORT are kept;
# TELEGRAM_CALL_IP is the environment's, else IP. The calls' range may not
# overlap another UDP port the deployment publishes (the server's and the
# other parts' port= lines).

tackygram_sum() { printf '%s:%s' "$1" "$2" | cksum | cut -d' ' -f1; }
# whether the pair in the deployment's env is one make env took from `api`
tackygram_ours() {
    tg_was=$(sed -n 's/^# the API id is the default of this tree, //p' "$state/tackygram/env" 2>/dev/null) || return 1
    [ -n "$tg_was" ] && [ "$tg_was" = "$(tackygram_sum "$(saved tackygram/env TG_API_ID || :)" "$(saved tackygram/env TG_API_HASH || :)")" ]
}
tackygram_show() {      # make show's words: whose API id, never which
    if [ -z "$(saved tackygram/env TG_API_ID || :)" ] || [ -z "$(saved tackygram/env TG_API_HASH || :)" ]; then
        echo "Telegram's API id: none yet, the gateway cannot start (docs/telegram.md)"
    elif tackygram_ours; then echo "Telegram's API id: ours, the default"
    else echo "Telegram's API id: your own"; fi
}

tackygram_check() {
    # given (an empty one is not), else the operator's own that is kept, else ours; one of the two alone is never paired with ours
    tg_api=own tg_api_id=${TELEGRAM_API_ID:-} tg_api_hash=${TELEGRAM_API_HASH:-}
    if ! tackygram_ours; then
        [ -n "$tg_api_id" ] || tg_api_id=$(saved tackygram/env TG_API_ID || :)
        [ -n "$tg_api_hash" ] || tg_api_hash=$(saved tackygram/env TG_API_HASH || :)
    fi
    if [ -z "$tg_api_id$tg_api_hash" ] && [ -f "$here/components/tackygram/api" ]; then
        tg_api_id=$(sed -n 's/^TELEGRAM_API_ID=//p' "$here/components/tackygram/api")
        tg_api_hash=$(sed -n 's/^TELEGRAM_API_HASH=//p' "$here/components/tackygram/api")
        if [ -n "$tg_api_id" ] && [ -n "$tg_api_hash" ]; then tg_api=ours; else tg_api_id= tg_api_hash=; fi
    fi
    tg_call_ports=$(keep tackygram/env TELEGRAM_CALL_PORTS 50300-50399 TACKYGRAM_CALL_PORTS)
    tg_test_dc=$(keep tackygram/env ENABLE_TELEGRAM_TEST '' TACKYGRAM_TEST_DC)
    tg_call_stun=$(keep tackygram/env TELEGRAM_CALL_STUN "stun:$DOMAIN:3478" TACKYGRAM_CALL_STUN)   # the server's own
    tg_call_ip=${TELEGRAM_CALL_IP:-$IP}
    tg_https_port=$(keep compose.env TELEGRAM_HTTPS_PORT 5444)
    case $tg_https_port in ''|0*|*[!0-9]*) die "TELEGRAM_HTTPS_PORT is a port, not '$tg_https_port'" ;; esac
    [ "$tg_https_port" -le 65535 ] || die "TELEGRAM_HTTPS_PORT is a port, not '$tg_https_port'"
    case $tg_call_ports in [1-9]*-[1-9]*) ;; *) die "TELEGRAM_CALL_PORTS is a range, min-max, not '$tg_call_ports'" ;; esac
    tg_lo=${tg_call_ports%-*} tg_hi=${tg_call_ports#*-}
    case $tg_lo$tg_hi in *[!0-9]*) die "TELEGRAM_CALL_PORTS is a range, min-max, not '$tg_call_ports'" ;; esac
    [ "$tg_lo" -le "$tg_hi" ] && [ "$tg_hi" -le 65535 ] || die "TELEGRAM_CALL_PORTS is a range, min-max, not '$tg_call_ports'"
    # the deployment's other UDP ports: one port published twice makes
    # compose refuse to start, or worse
    tg_clash=$(taken udp | while read -r r what; do
        [ "$tg_hi" -lt "${r%-*}" ] || [ "$tg_lo" -gt "${r#*-}" ] || { echo "$what"; break; }
    done)
    [ -z "$tg_clash" ] ||
        die "TELEGRAM_CALL_PORTS=$tg_call_ports overlaps $tg_clash, on UDP: give the gateway's calls another range, such as the default 50300-50399"
    [ "$tg_test_dc" != 0 ] || tg_test_dc=
    case $tg_test_dc in ''|1) ;; *) die "ENABLE_TELEGRAM_TEST is yes or no, not '$tg_test_dc'" ;; esac
}

tackygram_compose() {   # compose.env's lines
    echo "TELEGRAM_CALL_PORTS=$tg_call_ports"
    echo "TELEGRAM_HTTPS_PORT=$tg_https_port"
}

# its env, and its key handed to the container's user through a container
# of the server's image (the gateway refuses a key others can read)
tackygram_write() {
    dir=$state/tackygram
    mkdir -p "$dir"
    chmod 0700 "$dir"
    # the lines make env writes, then every other KEY=value line of the
    # file as it was (settings added by hand), in their order
    own=$(echo TACKYGRAM_DOMAIN COMPONENT_SECRET TG_API_ID TG_API_HASH TACKYGRAM_CALL_PORTS TACKYGRAM_CALL_IP \
        TACKYGRAM_CALL_STUN TACKYGRAM_TEST_DC TACKYGRAM_HTTP_LISTEN TACKYGRAM_HTTPS_LISTEN \
        TACKYGRAM_TLS_CERT TACKYGRAM_TLS_KEY TACKYGRAM_PROXY_URL)
    (umask 077; { printf '%s\n' '# make env: the Telegram gateway (rewritten by every make env WITH_TELEGRAM=yes;' \
        '# other KEY=value lines added by hand are kept, after these)'
        [ "$tg_api" != ours ] || echo "# the API id is the default of this tree, $(tackygram_sum "$tg_api_id" "$tg_api_hash")"
        printf '%s\n' \
        "TACKYGRAM_DOMAIN=telegram.$DOMAIN" "COMPONENT_SECRET=$secret_telegram" \
        "TG_API_ID=$tg_api_id" "TG_API_HASH=$tg_api_hash" \
        "TACKYGRAM_CALL_PORTS=$tg_call_ports" "TACKYGRAM_CALL_IP=$tg_call_ip" \
        "TACKYGRAM_CALL_STUN=$tg_call_stun" \
        "TACKYGRAM_HTTP_LISTEN=off" "TACKYGRAM_HTTPS_LISTEN=:$tg_https_port" \
        "TACKYGRAM_TLS_CERT=/run/tls/cert.pem" "TACKYGRAM_TLS_KEY=/run/tls/key.pem" \
        "TACKYGRAM_PROXY_URL=https://$DOMAIN:$tg_https_port/tg/"
        [ -z "$tg_test_dc" ] || echo "TACKYGRAM_TEST_DC=$tg_test_dc"
        [ ! -f "$dir/env" ] || grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$dir/env" | while IFS= read -r l; do
            case " $own " in *" ${l%%=*} "*) ;; *) printf '%s\n' "$l" ;; esac
        done; } > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    if [ ! -e "$dir/key" ]; then
        rm -f "$dir/key.tmp"; (umask 077; openssl rand -hex 32 > "$dir/key.tmp")
        "$ENGINE" run --rm --user 0 --entrypoint sh -v "$dir:/k:Z" "$IMAGE" \
            -c 'chown 65534:65534 /k/key.tmp && chmod 0400 /k/key.tmp && mv /k/key.tmp /k/key'
    fi
    echo "make env: Telegram: telegram.$DOMAIN$([ "$tg_test_dc" != 1 ] || echo " on Telegram's test servers"), calls on udp $tg_call_ports at $tg_call_ip, media links on https://$DOMAIN:$tg_https_port/tg/$([ "$tg_api" != ours ] || echo ", with our API id (docs/telegram.md)"
        [ -n "$tg_api_id" ] && [ -n "$tg_api_hash" ] ||
        echo "; no Telegram API credentials yet: make env ... WITH_TELEGRAM=yes TELEGRAM_API_ID= TELEGRAM_API_HASH=")" >&2
}
