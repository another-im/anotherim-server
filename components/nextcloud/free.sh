# scripts/free-name.sh: the account there and its files. The next one of that name would not get at them (docs/nextcloud.md), nor in.
nextcloud_ties() { echo "ALL FILES IN NEXTCLOUD, deleted"; }
nextcloud_free() {  # nextcloud_free ADDRESS
    [ "${1#*@}" = "$DOMAIN" ] || { echo "nobody of ${1#*@} is there"; return 0; }
    # (UserBackend::name: such a name never was let in)
    case ${1%@*} in *[!a-z0-9_.-]*) echo "cannot have had anything there"; return 0 ;; esac
    YES=1 "$here/components/nextcloud/ctl.sh" "$DOMAIN" delete "${1%@*}" 2>&1
}
