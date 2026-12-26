# make check with UPLOAD_STORE=s3: what the program in front of the uploads says of itself
s3uploads_check_dns() {
    echo "--- the uploads in S3"
    _o=$(cd "$here" && PODMAN_COMPOSE_WARNING_LOGS=false ${ENGINE:-podman} compose --env-file "$state/compose.env" exec -T s3uploads /s3uploads status 2>/dev/null) && _ok=ok || _ok=WRONG
    [ -n "$_o" ] || _o="WRONG: it does not run (make up; its log: make logs)"
    printf '%s\n' "$_o" | grep -v '^WRONG: ' | while read -r _l; do say -- "uploads" "$_l"; done
    if [ $_ok = ok ]; then say ok "uploads" "the store answers, and has every file that is not here"
    else say WRONG "uploads" "$(printf '%s\n' "$_o" | sed -n 's/^WRONG: //p')"; fi
}
