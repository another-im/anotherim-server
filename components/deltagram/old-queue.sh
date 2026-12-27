# The queue of a gateway of the line before 0.1 (0.0.6), read by scripts/env.sh
# and up.sh here. That gateway sent mail itself, out of a queue of its own,
# which 0.1 does not know how to send and does not start over. So the new
# engine is asked, on the old one's store and with no network, whether
# anything waits there. One engine at a time has the store: the old gateway
# stops for those seconds.
#
# dg_queue PROJECT IMAGE [-drop-old-queue]: sets dg_count, "N mails of M
# accounts" or empty, and dg_ran, the old gateway's container when it ran;
# prints what the engine says of each mail it drops. Fails when mails wait, or
# when the engine does not start for another reason (dg_said, and no dg_count).
# dg_again: the old gateway goes on.
dg_queue() {
    dg_ran= dg_count=
    # (Podman takes an empty name for every project there is)
    [ -n "$1" ] || { dg_said="$state/compose.env has no COMPOSE_PROJECT_NAME: make env ... writes it anew"; return 1; }
    # (the new image first: the old gateway is to be away for seconds, not for a download)
    dg_said=$("$ENGINE" image inspect "$2" 2>&1 >/dev/null || "$ENGINE" pull -q "$2" 2>&1 >/dev/null) || return 1
    dg_ran=$("$ENGINE" ps -q --filter "label=com.docker.compose.project=$1" --filter "label=com.docker.compose.service=deltagram" 2>/dev/null) ||
        { dg_ran= dg_said="the engine does not say whether the old gateway runs"; return 1; }     # (two engines would have one store)
    [ -z "$dg_ran" ] || "$ENGINE" stop $dg_ran >/dev/null
    dg_rc=0
    dg_said=$("$ENGINE" run --rm --network none -e CREDENTIALS_DIRECTORY=/run/credentials \
        -v "$1_deltagram:/var/lib/deltagram" -v "$state/deltagram/key:/run/credentials/gateway-key:ro,z" \
        --entrypoint postimeesd "$2" -domain "$DOMAIN" -data /var/lib/deltagram \
        -milter 127.0.0.1:8001 -lmtp 127.0.0.1:8002 -inner 127.0.0.1:8003 ${3:+"$3"} </dev/null 2>&1) || dg_rc=$?
    echo "$dg_said" | grep 'old queue dropped' >&2 || :
    [ $dg_rc != 0 ] || return 0
    dg_count=$(echo "$dg_said" | sed -n 's/.* still holds \([0-9]* mails of [0-9]* accounts\).*/\1/p' | head -1)
    return 1
}
dg_again() { [ -z "$dg_ran" ] || "$ENGINE" start $dg_ran >/dev/null; }
