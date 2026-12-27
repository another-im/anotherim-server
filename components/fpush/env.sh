# fpush's part of make env (PUSH_SERVICE=fpush), read by scripts/env.sh.
#
#   state/<domain>/fpush/   each file 0640, its group fpush's (65534)
#     modules.json   fpush's own "pushModules" block, the operator's
#     the key files  it names, as /etc/fpush/<file>
#     settings.json  rewritten: push.<domain>'s secret, the server, and
#                    modules.json as it is
#
# PUSH_FPUSH_KEYS=<directory> has modules.json and the key files; they are copied
# once, and again whenever it is given. Nothing of them is ever printed.

fpush_names() { grep -oE '"[A-Za-z]*Path"[[:space:]]*:[[:space:]]*"[^"]*"' "$1" | sed 's/.*"\([^"]*\)"$/\1/'; }

fpush_check() {
    fpush_from=${PUSH_FPUSH_KEYS:-$state/fpush}
    [ -f "$fpush_from/modules.json" ] || {
        [ -z "${PUSH_FPUSH_KEYS:-}" ] || die "PUSH_FPUSH_KEYS=$PUSH_FPUSH_KEYS: there is no modules.json in it (docs/push.md shows one)"
        die "PUSH_SERVICE=fpush needs your app's keys: PUSH_FPUSH_KEYS=<a directory with modules.json and the key files it names> (docs/push.md)"
    }
    [ "$(tr -d ' \t\r\n' < "$fpush_from/modules.json" | head -c 2)" = '{"' ] && ! grep -q '"pushModules"\|"componentKey"' "$fpush_from/modules.json" ||
        die "$fpush_from/modules.json is fpush's \"pushModules\" block alone: {\"<name>\": {\"type\": \"apple\" or \"google\", ...}}. make env writes the rest of its settings"
    fpush_files=$(fpush_names "$fpush_from/modules.json")
    [ -n "$fpush_files" ] || die "$fpush_from/modules.json names no key file (certFilePath for Apple, fcmSecretPath for Google)"
    for f in $fpush_files; do
        case $f in /etc/fpush/*/*|/etc/fpush/|/etc/fpush/settings.json|/etc/fpush/modules.json) f= ;; /etc/fpush/*) ;; *) f= ;; esac
        [ -n "$f" ] || die "$fpush_from/modules.json: a key file is named /etc/fpush/<file>, where fpush finds what lies beside modules.json"
        [ -f "$fpush_from/${f#/etc/fpush/}" ] && [ -r "$fpush_from/${f#/etc/fpush/}" ] || die "modules.json names $f, and $fpush_from/${f#/etc/fpush/} is not there or cannot be read"
    done
}

fpush_write() {
    dir=$state/fpush
    mkdir -p "$dir"
    if [ -n "${PUSH_FPUSH_KEYS:-}" ]; then
        for f in modules.json $fpush_files; do
            f=${f#/etc/fpush/}
            (umask 077; cat "$PUSH_FPUSH_KEYS/$f" > "$dir/$f.tmp") && mv -f "$dir/$f.tmp" "$dir/$f"
        done
    fi
    (umask 077; {
        printf '{\n  "component": {"componentHostname": "push.%s", "componentKey": "%s",\n' "$DOMAIN" "$secret"
        printf '                "serverHostname": "%s", "serverPort": 5347},\n  "pushModules":\n' "$SERVER"
        cat "$dir/modules.json"
        printf '\n}\n'
    } > "$dir/settings.json.tmp")
    mv -f "$dir/settings.json.tmp" "$dir/settings.json"
    to_group "$dir"
    echo "make env: push: $(push_words). another.im's apps get no push from it" >&2
}
