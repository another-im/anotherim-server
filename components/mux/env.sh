# The group rooms' part of make env (WITH_MUX=yes), read by scripts/env.sh.
#
#   state/<domain>/mux/   0700
#     env   0600, rewritten: conference.<domain>, the server's domain, the port of
#           its component listener (the server's component_port, else its
#           own, 5348), its own secret, and MUX_WEB (GUESTS_WEB, mux -web: the web app
#           whose guest page takes the rooms' guests, default
#           https://web.<domain>/, empty for none and with ENABLE_GUESTS=no), and
#           MUX_POLICY_CREATE_BY_PRESENCE (ENABLE_ROOMS_BY_JOIN, below)

# With more domains (DOMAINS, ROOMS_DOMAINS) there is one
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

mux_files() {   # compose files beside the description's
    [ -z "$(mux_others)$(mux_norooms)" ] || echo "state/$DOMAIN/compose.rooms.yaml"
}

# Whether an ordinary client makes a room by entering an address
# nobody uses, as it does on a server's own rooms (MUX's
# -policy-create-by-presence, off in MUX itself; from MUX 0.4.0 on, by
# MUX_POLICY_CREATE_BY_PRESENCE in its env, which an older MUX ignores).
# ENABLE_ROOMS_BY_JOIN, 1 or 0, kept in compose.env. Not given: 1 for a deployment
# made new with WITH_MUX=yes, 0 for one that had started before. There the
# server had rooms of its own, and an old room's address looks unused to
# MUX: whoever still has it bookmarked would own a new, empty room by the
# old name.
mux_check() {
    mux_by_join=${ENABLE_ROOMS_BY_JOIN:-$(saved compose.env ENABLE_ROOMS_BY_JOIN || :)}
    [ -n "$mux_by_join" ] || mux_by_join=$(started && echo 0 || echo 1)
    case $mux_by_join in 0|1) ;; *) die "ENABLE_ROOMS_BY_JOIN is yes or no, not '$mux_by_join'" ;; esac
}

mux_compose() {     # compose.env's lines
    echo "MUX_PUBLIC_IP=$IP"
    echo "ENABLE_ROOMS_BY_JOIN=$mux_by_join"
}

mux_write() {
    dir=$state/mux
    # without guests MUX names no web app for them, so that clients offer no
    # link for a guest; the operator's waits in a comment line for their return
    MUX_WEB=$(printenv GUESTS_WEB || saved mux/env '#MUX_WEB' || saved mux/env MUX_WEB || echo "https://web.$DOMAIN/")
    if [ "$guests" = 1 ]; then web="MUX_WEB=$MUX_WEB"; else web=$(printf '#MUX_WEB=%s\nMUX_WEB=' "$MUX_WEB"); fi
    mkdir -p "$dir"
    chmod 0700 "$dir"
    (umask 077; printf '%s\n' '# make env: the group rooms, MUX (rewritten by every make env)' \
        "MUX_DOMAIN=conference.$DOMAIN" "MUX_SERVER=$DOMAIN" "MUX_PORT=$(sget component_port || cget mux component_port)" \
        "COMPONENT_SECRET=$secret_mux" \
        "$web" "MUX_POLICY_CREATE_BY_PRESENCE=$mux_by_join" > "$dir/env.tmp")
    mv "$dir/env.tmp" "$dir/env"
    # the other domains' instances, and the first one's creation policy
    # when a domain has none (its accounts count as the first's own there)
    for d in $(ls "$state" | sed -n 's/^mux-//p'); do
        has_word "$d" $(mux_others) || echo "make env: state/$DOMAIN/mux-$d is no instance's any more: its env is left there, its store is the volume mux-$(echo "$d" | tr . -)" >&2
    done
    if [ -n "$(mux_others)$(mux_norooms)" ]; then
        { echo "# make env: one MUX for each other domain that has rooms (WITH_MUX=yes with DOMAINS; rewritten by every make env)"
          echo "services:"
          if [ -n "$(mux_norooms)" ]; then
              # compose/mux.yaml's command again, with the creation policy: the
              # accounts of the domains without rooms are local to this one
              echo "  mux:"
              echo "    command: [\"-data\", \"/var/lib/mux\", \"-public-ip\", \"\${MUX_PUBLIC_IP:?}\","
              echo "              \"-voice-bind\", \"0.0.0.0:7880\", \"-turn\", \"off\", \"-voice-turn-udp\", \"3479\", \"-voice-turn-tls\", \"5349\","
              echo "              \"-turn-host\", \"\${DOMAIN:?}\", \"-tls-cert\", \"/run/tls/cert.pem\", \"-tls-key\", \"/run/tls/key.pem\","
              echo "              \"-anonymous-users\", \"^[0-9]{16,}\$\$\", \"-policy-local\", \"$DOMAIN $(mux_norooms | xargs)\"]"
          fi
          for d in $(mux_others); do
              n=mux-$(echo "$d" | tr . -)
              echo "  $n:"
              echo "    image: \${MUX_IMAGE:?}"       # (written out: what compose \`extends\` it takes paths from another directory)
              echo "    depends_on: [ejabberd, mux-tls]"
              echo "    environment: {MUX_HOST: ejabberd}"
              echo "    restart: unless-stopped"
              echo "    command: [\"-data\", \"/var/lib/mux\", \"-voice\", \"off\", \"-turn\", \"off\","
              echo "              \"-tls-cert\", \"/run/tls/cert.pem\", \"-tls-key\", \"/run/tls/key.pem\"]"
              echo "    env_file:"
              echo "      - state/$DOMAIN/mux-$d/env"
              echo "    volumes:"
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
                "COMPONENT_SECRET=$(mux_secret_of "$d")" "MUX_WEB=" "MUX_POLICY_CREATE_BY_PRESENCE=$mux_by_join" > "$state/mux-$d/env.tmp")
            mv "$state/mux-$d/env.tmp" "$state/mux-$d/env"
            echo "make env: group rooms (MUX) of $d: conference.$d, a MUX of its own (its store the volume mux-$(echo "$d" | tr . -)); no voice and no guests there: those are $DOMAIN's" >&2
        done
    else
        rm -f "$state/compose.rooms.yaml"
    fi
    # its image: the default's note, or that the one the deployment keeps is another
    if [ "$MUX_IMAGE" = "$(part_image mux || :)" ]; then echo "make env: rooms: these rooms run on $(cget mux image_note) ($MUX_IMAGE)" >&2
    else echo "make env: rooms: this deployment keeps its MUX, $MUX_IMAGE. An ordinary client makes a room by joining only with MUX 0.4 and later" >&2; fi
    case $mux_by_join in
        1) echo "make env: rooms: a client makes a room by entering an address nobody uses, as on a server's own rooms (ENABLE_ROOMS_BY_JOIN=yes; from MUX 0.4.0 on)" >&2 ;;
        0) echo "make env: rooms: ordinary clients cannot make rooms by entering an unused address (ENABLE_ROOMS_BY_JOIN=no): the address of a room that was left behind looks unused to MUX, and whoever still has it bookmarked would own a new, empty room by that name. ENABLE_ROOMS_BY_JOIN=yes turns it on" >&2 ;;
    esac
    echo "make env: group rooms (MUX): conference.$DOMAIN, open to other servers; make dns lists it, the certificate names it; $(is_on livekit && echo "its voice on LiveKit beside it" || echo "voice on UDP 50000-50200, TCP 7881, TURN UDP 3479 and TLS 5349, announced at $IP; sfu.$DOMAIN wants your TLS proxy to 127.0.0.1:7880")" >&2
}
