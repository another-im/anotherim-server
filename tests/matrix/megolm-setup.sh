# tests/matrix.sh's set-up for the Megolm channels' block (MATRIX_ONLY=megolm),
# sourced before the rig comes up (ENGINE, IMAGE, state, here, COMPOSE_FILE):
# the gateway must take mux.another.test as the Matrix user @mux:another.test
# (mod_matrix_gw's option service_users, mux-megolm-0's N1). An image whose
# ejabberd.yml names it already is run as it is; for one that does not, the
# rig runs the image's own ejabberd.yml with the option added under
# mod_matrix_gw (state/another.test/megolm/ejabberd.yml, mounted over it by
# an override file of its own), and says so.
megolm_dir=$state/megolm
mkdir -p "$megolm_dir"
"$ENGINE" run --rm --entrypoint cat "$IMAGE" /opt/ejabberd/conf/ejabberd.yml > "$megolm_dir/ejabberd.image.yml" 2>/dev/null || true
if [ -s "$megolm_dir/ejabberd.image.yml" ] && ! grep -q 'service_users' "$megolm_dir/ejabberd.image.yml"; then
    awk '{ print } /^  mod_matrix_gw:$/ {
        print "    service_users:"
        print "      - host: \"mux.@DOMAIN@\""
        print "        user: mux"
        print "        name: MUX"
    }' "$megolm_dir/ejabberd.image.yml" > "$megolm_dir/ejabberd.yml"
    chmod 0644 "$megolm_dir/ejabberd.yml"
    printf '%s\n' "services:" "  ejabberd:" "    volumes:" \
        "      - $megolm_dir/ejabberd.yml:/opt/ejabberd/conf/ejabberd.yml:ro,z" > "$megolm_dir/override.yaml"
    COMPOSE_FILE=$COMPOSE_FILE:$megolm_dir/override.yaml
    echo "note: $IMAGE's ejabberd.yml has no service_users; the rig adds {host: mux.another.test, user: mux, name: MUX}"
fi
