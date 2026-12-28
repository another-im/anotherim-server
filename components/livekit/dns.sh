# make check for LiveKit (WITH_LIVEKIT=yes): does it answer at https://sfu.<domain>/, and does it send a stranger away.
livekit_check_dns() {
    echo "--- the group calls"
    _n=sfu.$DOMAIN _to="your TLS proxy to 127.0.0.1:7880, with WebSocket (docs/livekit.md)"
    # its signalling without a token: LiveKit answers 401
    case $(fetch "$_n" /rtc/validate | head -n 1) in
        *' 401'*) say ok "https://$_n/" "LiveKit answers, and lets nobody in without a token" ;;
        '') say WRONG "https://$_n/" "nothing answers there, so nobody can join a group call; needed: $_to" ;;
        *) say WRONG "https://$_n/" "something else than LiveKit answers there; needed: $_to" ;;
    esac
}
