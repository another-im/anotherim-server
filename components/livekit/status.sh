# make status: the calls now, by LiveKit's own count; no names
livekit_status() {
    _m=$("$@" exec -T livekit wget -q -T 5 -O - http://127.0.0.1:6789/metrics 2>/dev/null) || {
        echo "WRONG  LiveKit does not answer: nobody can join a group call (make logs)"; return 1; }
    printf '%s\n' "$_m" | awk '/^livekit_room_total/ { r += $NF } /^livekit_participant_total/ { p += $NF }
        END { printf "ok     LiveKit: %d %s, %d %s\n", r, r == 1 ? "call" : "calls", p, p == 1 ? "person" : "people" }'
}
