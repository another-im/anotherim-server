# The group rooms' part of make env (MUX=1), read by env.sh.
#
#   state/<domain>/mux/   0700
#     env   0600, rewritten: mux.<domain> (conference.<domain> with
#           ROOMS=mux), the server's domain, the port of
#           its component listener (the server's component_port, else its
#           own, 5348), its own secret, and MUX_WEB (mux -web: the web app
#           whose guest page takes the rooms' guests, default
#           https://web.<domain>/, empty for none)
#
# Other servers reach mux.<domain> over federation, so make dns lists it
# and the certificate names it (name= in its description).

# With ROOMS=mux and more domains (MORE_DOMAINS, ROOMS_DOMAINS) there is one
# MUX a domain that has rooms: the first domain's is the service `mux` as
# ever, with the voice and the guests; each other one is a service
# mux-<domain> of its own, conference.<its domain>, with its own secret, its
# own store (the volume mux-<domain>) and no voice (-voice off: every box
# would start a LiveKit on the same ports). They are written into
# state/<domain>/compose.rooms.yaml, which make env adds to compose's files;
# their envs are state/<domain>/mux-<their domain>/env. The server's
# component map (MUX_COMPONENT) names every one with its secret.

mux_others() {  # the other domains that have a MUX of their own
    [ "$rooms" = mux ] || return 0
    for _d in $more; do ! has_rooms "$_d" || echo "$_d"; done
}
mux_norooms() { # the domains without rooms, whose accounts make theirs at the first domain's MUX
    [ "$rooms" = mux ] || return 0
    for _d in $more; do has_rooms "$_d" || echo "$_d"; done
}

# The component map, after the frame made it for the first name: every
# other instance's name with a secret of its own, kept when it has one; and
# no name that is no instance's any more.
mux_secrets() {
    line=$(sed -n 's/^EJABBERD_MACRO_MUX_COMPONENT=//p' "$state/secrets.env")
    first=$(rooms_label mux).$DOMAIN
    want="$first: {password: $secret_mux}"
    for d in $(mux_others); do
        s=$(printf '%s\n' "$line" | sed -n "s/.*[{ ]conference\.$d: {password: \([A-Za-z0-9]*\)}.*/\1/p")
        want="$want, conference.$d: {password: ${s:-m$(rand)}}"
    done
    [ "$line" = "{$want}" ] || {
        (umask 077; { grep -v '^EJABBERD_MACRO_MUX_COMPONENT=' "$state/secrets.env" || :
            echo "EJABBERD_MACRO_MUX_COMPONENT={$want}"; } > "$state/secrets.env.tmp")
        mv "$state/secrets.env.tmp" "$state/secrets.env"
    }
}
mux_secret_of() {   # mux_secret_of DOMAIN: its instance's secret, from the map
    sed -n "s/^EJABBERD_MACRO_MUX_COMPONENT=.*[{ ]conference\.$1: {password: \([A-Za-z0-9]*\)}.*/\1/p" "$state/secrets.env"
}

# ROOMS=mux: whether an ordinary client makes a room by entering an address
# nobody uses, as it does on a server's own rooms (MUX's
# -policy-create-by-presence, off in MUX itself). ROOMS_BY_JOIN, 1 or 0,
# kept in compose.env. Not given: 1 for a deployment made new with
# ROOMS=mux, 0 for one that was there before. There the server had rooms
# of its own, and until they are converted an old room's address looks
# unused to MUX: whoever still has it bookmarked would own a new, empty
# room by the old name. With 1 the MUX image is asked whether it has the
# option (0.4.0-beta3 on; an older MUX does not start with it): given the
# option and one nobody has, it names the first it does not know.
mux_check() {
    mux_by_join= mux_flag=
    if [ "$rooms" != mux ]; then
        [ -z "${ROOMS_BY_JOIN:-}" ] || die "ROOMS_BY_JOIN is for ROOMS=mux: beside the server's own rooms (MUX=1) a room of MUX is made by MUX's own request"
        return 0
    fi
    mux_by_join=${ROOMS_BY_JOIN:-$(saved compose.env ROOMS_BY_JOIN || :)}
    [ -n "$mux_by_join" ] || mux_by_join=$([ -f "$state/compose.env" ] && echo 0 || echo 1)
    case $mux_by_join in 0|1) ;; *) die "ROOMS_BY_JOIN is 0 or 1, not '$mux_by_join'" ;; esac
    [ "$mux_by_join" = 1 ] || return 0
    mux_asked=$("$ENGINE" run --rm --network none --entrypoint /usr/local/bin/mux "$MUX_IMAGE" -policy-create-by-presence 1 -asked-by-make-env 1 2>&1 || :)
    case $mux_asked in
        *'unknown option -asked-by-make-env'*) mux_flag=1 ;;
        *'unknown option -policy-create-by-presence'*) mux_flag=older ;;
        *) mux_flag=unasked ;;
    esac
}

mux_files() {   # compose files beside the description's
    [ -z "$(mux_others)$(mux_norooms)" ] && [ "$mux_flag" != 1 ] || echo "state/$DOMAIN/compose.rooms.yaml"
}

mux_compose() {     # compose.env's lines
    echo "MUX_PUBLIC_IP=$IP"
    [ -z "$mux_by_join" ] || echo "ROOMS_BY_JOIN=$mux_by_join"
}

mux_write() {
    dir=$state/mux
    MUX_WEB=$(keep mux/env MUX_WEB "https://web.$DOMAIN/")
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the group rooms, MUX (rewritten by every make env MUX=1)' \
        "MUX_DOMAIN=$(rooms_label mux).$DOMAIN" "MUX_SERVER=$DOMAIN" "MUX_PORT=$(sget component_port || cget mux component_port)" \
        "COMPONENT_SECRET=$secret_mux" \
        "MUX_WEB=${MUX_WEB-https://web.$DOMAIN/}" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    # the other domains' instances, and the first one's creation policy
    # when a domain has none (its accounts count as the first's own there)
    for d in $(ls "$state" | sed -n 's/^mux-//p'); do
        has_word "$d" $(mux_others) || echo "make env: state/$DOMAIN/mux-$d is no instance's any more: its env is left there, its store is the volume mux-$(echo "$d" | tr . -)" >&2
    done
    by_join=; [ "$mux_flag" != 1 ] || by_join=', "-policy-create-by-presence", "1"'
    if [ -n "$(mux_others)$(mux_norooms)$by_join" ]; then
        { echo "# make env: what ROOMS=mux adds to MUX's services (rewritten by every make env): rooms made by joining"
          echo "# (ROOMS_BY_JOIN), and with MORE_DOMAINS one MUX for each other domain that has rooms"
          echo "services:"
          if [ -n "$(mux_norooms)$by_join" ]; then
              # compose.mux.yaml's command again, with the creation policy: a
              # room made by joining, and the accounts of the domains
              # without rooms local to this one
              echo "  mux:"
              echo "    command: [\"-data\", \"/var/lib/mux\", \"-public-ip\", \"\${MUX_PUBLIC_IP:?}\","
              echo "              \"-voice-bind\", \"0.0.0.0:7880\", \"-turn\", \"off\", \"-voice-turn-udp\", \"3479\", \"-voice-turn-tls\", \"5349\","
              echo "              \"-turn-host\", \"\${DOMAIN:?}\", \"-tls-cert\", \"/run/tls/cert.pem\", \"-tls-key\", \"/run/tls/key.pem\","
              echo "              \"-anonymous-users\", \"^[0-9]{16,}\$\$\"$([ -z "$(mux_norooms)" ] || echo ", \"-policy-local\", \"$DOMAIN $(mux_norooms | xargs)\"")$by_join]"
          fi
          for d in $(mux_others); do
              n=mux-$(echo "$d" | tr . -)
              echo "  $n:"
              echo "    extends: {file: compose.mux.yaml, service: mux}"
              echo "    command: [\"-data\", \"/var/lib/mux\", \"-voice\", \"off\", \"-turn\", \"off\","
              echo "              \"-tls-cert\", \"/run/tls/cert.pem\", \"-tls-key\", \"/run/tls/key.pem\"$by_join]"
              echo "    env_file: !override"
              echo "      - state/$DOMAIN/mux-$d/env"
              echo "    volumes: !override"
              echo "      - $n:/var/lib/mux"
              echo "      - mux-tls:/run/tls:ro"
          done
          [ -z "$(mux_others)" ] || { echo "volumes:"; for d in $(mux_others); do echo "  mux-$(echo "$d" | tr . -):"; done; }
        } > "$state/compose.rooms.yaml.tmp"
        mv "$state/compose.rooms.yaml.tmp" "$state/compose.rooms.yaml"
        for d in $(mux_others); do
            mkdir -p "$state/mux-$d"; chmod 0700 "$state/mux-$d"
            (umask 077; printf '%s\n' "# make env: the group rooms of $d, a MUX of its own (rewritten by every make env)" \
                "MUX_DOMAIN=conference.$d" "MUX_SERVER=$d" "MUX_PORT=$(sget component_port || cget mux component_port)" \
                "COMPONENT_SECRET=$(mux_secret_of "$d")" "MUX_WEB=" > "$state/mux-$d/env.tmp")
            mv "$state/mux-$d/env.tmp" "$state/mux-$d/env"
            echo "make env: group rooms (MUX) of $d: conference.$d, a MUX of its own (its store the volume mux-$(echo "$d" | tr . -)); no voice and no guests there: those are $DOMAIN's" >&2
        done
    else
        rm -f "$state/compose.rooms.yaml"
    fi
    case $mux_by_join/$mux_flag in
        1/1) echo "make env: rooms: a client makes a room by entering an address nobody uses, as on a server's own rooms (ROOMS_BY_JOIN=1)" >&2 ;;
        1/older) echo "make env: rooms: ordinary clients cannot make rooms with this MUX ($MUX_IMAGE): it has no -policy-create-by-presence, which MUX 0.4.0-beta3 on has. Our apps make them by MUX's own request. With a newer MUX_IMAGE, make env again" >&2 ;;
        1/unasked) echo "make env: rooms: $MUX_IMAGE could not be asked whether it lets a client make a room by entering an unused address (is the image here?), so that is left off and ordinary clients cannot make rooms. make env again once it can be run" >&2 ;;
        0/*) echo "make env: rooms: ordinary clients cannot make rooms by entering an unused address (ROOMS_BY_JOIN=0): off until the old rooms are converted, since an old room's address looks unused to MUX and whoever still has it bookmarked would own a new, empty room by that name. ROOMS_BY_JOIN=1 turns it on" >&2 ;;
    esac
    echo "make env: group rooms (MUX): $(rooms_label mux).$DOMAIN, open to other servers; make dns lists it, the certificate names it; voice on UDP 50000-50200, TCP 7881, TURN UDP 3479 and TLS 5349, announced at $IP; sfu.$DOMAIN wants your TLS proxy to 127.0.0.1:7880" >&2
}
