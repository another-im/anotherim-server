# tests/matrix.sh's setup for the MatrixRTC block (MATRIX_ONLY=rtc), sourced
# once the CA and Synapse's configuration are in place ($ca, $state, $here,
# $root are matrix.sh's), before the rig comes up:
#  - Synapse gets homeserver-rtc.yaml's flags and focus (the other blocks run
#    it without them)
#  - ejabberd gets the gateway's matrix-gw.yml with its RTC options
#    (RTC_GW_OPTS, below) after mod_matrix_gw's own, mounted over the image's
#    (compose.matrixrtc.yaml, RTC_EJABBERD_YML); none when the image has no
#    mod_matrix_gw_rtc (a gateway before MatrixRTC: the block's checks fail
#    on it, the rig still comes up)
#  - device-nortc's _build/ext: RTC_TACKY_SRC's (the integ/1.3 tree,
#    /data/another-im/wt-lt-rtc-fix by default) without matrixrtc/, as
#    hard links (RTC_NORTC_EXT)
#  - the mxrtc image (rtc.Dockerfile, RTC_CLIENT_IMAGE; bump its tag here
#    when that file changes)
RTC_TACKY_SRC=${RTC_TACKY_SRC:-/data/another-im/wt-lt-rtc-fix}
# its _build/ext, mounted apart: a tree whose _build is a symlink to another
# disk has none under /src in the container
RTC_TACKY_EXT=${RTC_TACKY_EXT:-$(readlink -f "$RTC_TACKY_SRC/_build/ext")}
export RTC_TACKY_EXT
RTC_CLIENT_IMAGE=${RTC_CLIENT_IMAGE:-localhost/anotherim-matrix-rig-rtc:1}
RTC_FOCUS=${RTC_FOCUS:-https://rtc.test}
export RTC_TACKY_SRC RTC_CLIENT_IMAGE RTC_FOCUS
cat "$here/matrix/homeserver-rtc.yaml" >> "$ca/homeserver.yaml"
# rtc-tls's certificate (matrix.sh's leaf)
if [ ! -f "$ca/rtc.crt" ] || ! openssl x509 -noout -ext subjectAltName -in "$ca/rtc.crt" 2>/dev/null | grep -q livekit2.test; then
    leaf rtc rtc.test livekit.test rtc2.test livekit2.test
    chmod 0644 "$ca"/rtc.*
fi

RTC_EJABBERD_YML=$state/matrix-gw-rtc.yml
if [ -z "${RTC_GW_OPTS+x}" ]; then
    if "$ENGINE" run --rm --entrypoint sh "$IMAGE" -c 'ls /opt/ejabberd-*/lib/ejabberd-*/ebin/mod_matrix_gw_rtc.beam' >/dev/null 2>&1; then
        RTC_GW_OPTS="    rtc_transports:
      - type: livekit
        livekit_service_url: \"$RTC_FOCUS\"
    rtc_member_format: auto"
    else
        RTC_GW_OPTS=
        echo "note  the image has no mod_matrix_gw_rtc: the gateway runs without MatrixRTC"
    fi
fi
awk -v opts="$RTC_GW_OPTS" '{ print } /^    matrix_id_as_jid: false$/ && opts != "" { print opts }' \
    "$root/ejabberd/matrix-gw.yml" > "$RTC_EJABBERD_YML"
chmod 0644 "$RTC_EJABBERD_YML"
export RTC_EJABBERD_YML

RTC_NORTC_EXT=$state/nortc-ext
if [ ! -d "$RTC_NORTC_EXT" ] || [ "$RTC_TACKY_SRC/_build/ext/core/tackycore.so" -nt "$RTC_NORTC_EXT/core/tackycore.so" ] \
        || ! cmp -s "$RTC_TACKY_SRC/_build/ext/core/tackycore.so" "$RTC_NORTC_EXT/core/tackycore.so" \
        || [ -e "$RTC_NORTC_EXT/ext" ]; then
    rm -rf "$RTC_NORTC_EXT"
    # hard links where the tree is on the same disk, else a copy (a failed
    # cp -al leaves a partial tree behind, which the copy must not land in)
    cp -al "$RTC_TACKY_SRC/_build/ext" "$RTC_NORTC_EXT" 2>/dev/null ||
        { rm -rf "$RTC_NORTC_EXT"; cp -a "$RTC_TACKY_SRC/_build/ext" "$RTC_NORTC_EXT"; }
    rm -rf "$RTC_NORTC_EXT/matrixrtc"
fi
export RTC_NORTC_EXT

"$ENGINE" image exists "$RTC_CLIENT_IMAGE" 2>/dev/null ||
    "$ENGINE" build -q -t "$RTC_CLIENT_IMAGE" -f "$here/matrix/rtc.Dockerfile" "$here/matrix" >/dev/null
