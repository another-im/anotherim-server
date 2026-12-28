# The group calls' media server's part of make env (WITH_LIVEKIT=yes), read by scripts/env.sh.
#
#   LIVEKIT_CALL_SIZE   the most people in one call, 10; in compose.env, for MUX too (-voice-max)
#
#   state/<domain>/livekit/   0700
#     env       0600, rewritten: LIVEKIT_CONFIG, LiveKit's whole configuration in a line (JSON is
#               YAML), and LIVEKIT_KEYS, the key pairs of those who may make rooms and tokens
#     mux.env   0600: the pair again, as MUX reads it. Made once and kept
livekit_check() {
    is_on mux || die "WITH_LIVEKIT=yes needs WITH_MUX=yes: LiveKit carries the calls, and somebody has to let people into them. MUX does it for its voice channels; the Matrix gateway will, and is not released yet"
    lk_size=$(pick compose.env LIVEKIT_CALL_SIZE 10)
    case $lk_size in 0*|*[!0-9]*|????*) die "LIVEKIT_CALL_SIZE is a number of people from 2 to 250, not '$lk_size'" ;; esac
    [ "$lk_size" -ge 2 ] && [ "$lk_size" -le 250 ] || die "LIVEKIT_CALL_SIZE is a number of people from 2 to 250, not '$lk_size'"
}

livekit_compose() {
    echo "LIVEKIT_CALL_SIZE=$lk_size"
    # for MUX's command in compose/livekit.yaml: whose accounts count as its own (components/mux/env.sh, mux_write)
    [ -z "$(mux_norooms)" ] || echo "MUX_LOCAL=$DOMAIN $(mux_norooms | xargs)"
}

# livekit_others IP: every IPv4 address but IP, as the 32 networks beside it
livekit_others() {
    echo "$1" | awk -F. '{
        n = (($1 * 256 + $2) * 256 + $3) * 256 + $4
        for (b = 0; b < 32; b++) {
            p = 2 ^ b; m = int(n / p); m = m % 2 ? m - 1 : m + 1; a = m * p
            printf "%s\"%d.%d.%d.%d/%d\"", b ? "," : "", int(a / 16777216), int(a / 65536) % 256, int(a / 256) % 256, a % 256, 32 - b
        }
    }'
}

livekit_write() {
    dir=$state/livekit
    mkdir -p "$dir"; chmod 0700 "$dir"
    lk_key=$(saved livekit/mux.env MUX_LIVEKIT_KEY || :) lk_secret=$(saved livekit/mux.env MUX_LIVEKIT_SECRET || :)
    [ -n "$lk_key" ] && [ -n "$lk_secret" ] || { lk_key=mux$(rand | head -c 12) lk_secret=$(rand); }
    # Nothing outside is asked: the address is given, no STUN is asked for it, and with ICE lite none for candidates.
    # A room is made by who gives the tokens, so an old token opens none. The media shares eight ports (with one for
    # each connection 201 ran out at some 300). The TURN relays to this LiveKit and nowhere else: LiveKit's own list lets a private
    # address of ours through (allow), and denies all but ours (deny).
    lk_config='{"port":7880,"bind_addresses":["0.0.0.0"],'
    lk_config=$lk_config'"rtc":{"udp_port":"50000-50007","tcp_port":7881,"node_ip":"'$IP'","use_external_ip":false,"use_ice_lite":true},'
    lk_config=$lk_config'"room":{"auto_create":false,"empty_timeout":300,"max_participants":'$lk_size'},'
    lk_config=$lk_config'"turn":{"enabled":true,"domain":"'$DOMAIN'","udp_port":3479,"tls_port":5349,"external_tls":false,"cert_file":"/run/tls/cert.pem","key_file":"/run/tls/key.pem",'
    lk_config=$lk_config'"relay_range_start":50100,"relay_range_end":50200,"allow_restricted_peer_cidrs":["'$IP'/32"],"deny_peer_cidrs":["::/0",'$(livekit_others "$IP")']},'
    lk_config=$lk_config'"prometheus":{"port":6789},"logging":{"level":"info"}}'
    (umask 077
        printf '%s\n' '# make env: LiveKit (rewritten by every make env)' "LIVEKIT_CONFIG=$lk_config" "LIVEKIT_KEYS={\"$lk_key\":\"$lk_secret\"}" > "$dir/env.tmp"
        printf '%s\n' "# make env: MUX's key to LiveKit (made once)" "MUX_LIVEKIT_KEY=$lk_key" "MUX_LIVEKIT_SECRET=$lk_secret" > "$dir/mux.env.tmp")
    mv "$dir/env.tmp" "$dir/env"; mv "$dir/mux.env.tmp" "$dir/mux.env"
    echo "make env: group calls: at most $lk_size people each (LIVEKIT_CALL_SIZE); LiveKit of its own in place of the one in MUX's image, announced at $IP: UDP 50000-50007 and 50100-50200, TCP 7881, TURN UDP 3479 and TLS 5349; sfu.$DOMAIN is your TLS proxy to 127.0.0.1:7880 (docs/livekit.md)" >&2
}

# make up: does the deployment's MUX take a LiveKit in the container beside it? 0.4-rc3 and older do not, and would only
# begin again and again. It is asked with a second setting that is wrong: a MUX that has no quarrel with the first names that one
livekit_up() {
    was_on livekit && ! has_word livekit $(saved compose.env PARTS_ELSEWHERE || :) || return 0
    _i=$(saved compose.env MUX_IMAGE) || return 0
    _a=$("$ENGINE" run --rm --network none -e COMPONENT_SECRET=x --entrypoint /usr/local/bin/mux "$_i" -domain a.b -data /tmp -voice-max 10 -livekit-api http://livekit:7880 -matrix-gateway x 2>&1) || :
    case $_a in
        *-matrix-gateway:*) ;;
        *-livekit-api:*|*'unknown option -voice-max'*) die "$_i is too old for WITH_LIVEKIT=yes: it takes no LiveKit in a container beside it. MUX 0.4-rc4 and later do (make env ... MUX_IMAGE=...), or WITH_LIVEKIT=no" ;;
        *) die "the image $_i cannot be asked whether it goes with WITH_LIVEKIT=yes (is it here, does the registry answer?): $(printf '%s' "$_a" | tail -n 1)" ;;
    esac
}
