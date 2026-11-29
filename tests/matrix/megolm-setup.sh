# tests/matrix.sh's set-up for the Megolm channels' block (MATRIX_ONLY=megolm),
# sourced before the rig comes up (ENGINE, IMAGE, state, here, COMPOSE_FILE):
# the gateway must take mux.another.test as the Matrix user @mux:another.test
# (mod_matrix_gw's option service_users, mux-megolm-0's N1). An image whose
# gateway configuration names it already is run as it is; for one that does
# not, the rig runs that configuration with the option added under
# mod_matrix_gw (state/another.test/megolm/<file>, mounted over it by an
# override file of its own), and says so. The gateway's configuration is
# conf/matrix-gw.yml (MATRIX_GW=1), or conf/ejabberd.yml in an image from
# before the gateway was a switch.
megolm_dir=$state/megolm
mkdir -p "$megolm_dir"
megolm_conf=/opt/ejabberd/conf/matrix-gw.yml
"$ENGINE" run --rm --entrypoint test "$IMAGE" -f "$megolm_conf" 2>/dev/null || megolm_conf=/opt/ejabberd/conf/ejabberd.yml
megolm_yml=$megolm_dir/$(basename "$megolm_conf")
"$ENGINE" run --rm --entrypoint cat "$IMAGE" "$megolm_conf" > "$megolm_yml.image" 2>/dev/null || true
if [ -s "$megolm_yml.image" ] && ! grep -q 'service_users' "$megolm_yml.image"; then
    awk '{ print } /^  mod_matrix_gw:$/ {
        print "    service_users:"
        print "      - host: \"mux.@DOMAIN@\""
        print "        user: mux"
        print "        name: MUX"
    }' "$megolm_yml.image" > "$megolm_yml"
    chmod 0644 "$megolm_yml"
    printf '%s\n' "services:" "  ejabberd:" "    volumes:" \
        "      - $megolm_yml:$megolm_conf:ro,z" > "$megolm_dir/override.yaml"
    COMPOSE_FILE=$COMPOSE_FILE:$megolm_dir/override.yaml
    echo "note: $IMAGE's $(basename "$megolm_conf") has no service_users; the rig adds {host: mux.another.test, user: mux, name: MUX}"
fi
