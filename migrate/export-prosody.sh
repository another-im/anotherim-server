#!/bin/sh
# The dump of a Prosody server for the migration (docs/migrate.md), run on
# its host as root or as Prosody's user, whether it runs or not:
#
#   export-prosody.sh inspect [HOST...]    what there is and what cannot come along; copies nothing
#   export-prosody.sh DIR [HOST...]        the dump, in DIR; no HOST: all of them
#
# DIR is made and belongs to Prosody's user; it holds the accounts' password
# hashes and every message. Again on the same DIR: only what is new of the
# archives. Nothing of the server is changed: its configuration (CONFIG,
# /etc/prosody/prosody.cfg.lua) is read through one of ours, which adds the
# module's directory and keeps the SQL storage from touching its tables.
set -eu
[ $# -ge 1 ] || { sed -n '2,12s/^# \{0,1\}//p' "$0"; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
CONFIG=${CONFIG:-/etc/prosody/prosody.cfg.lua}
user=${PROSODY_USER:-prosody}
if [ "$1" = inspect ]; then dir=inspect
else
    mkdir -p "$1"
    dir=$(cd "$1" && pwd)
    [ "$(id -u)" != 0 ] || chown "$user" "$dir"
    chmod 700 "$dir"
fi
shift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$here/mod_migrate_export.lua" "$work/"
# (its own plugin paths too: a storage module of the community may be in one)
paths=$(prosodyctl --config "$CONFIG" about 2>/dev/null | sed -n '/^Plugin directories:/,/^ *$/p' | sed -n 's/ - not a directory!$//; s/^  \(\/.*\)$/\1/p' |
    sed 's/[\\"]/\\&/g; s/.*/, "&"/' | tr -d '\n')
# the configuration's directory: what it includes by a relative name
cat > "$work/migrate.cfg.lua" <<LUA
Include "$CONFIG"
VirtualHost "*" { plugin_paths = { "$work"$paths }, sql_manage_tables = false,
	certificates = "$(dirname "$CONFIG")/certs" }
LUA
chmod 755 "$work"
chmod 644 "$work"/*
prosodyctl --config "$work/migrate.cfg.lua" mod_migrate_export "$dir" "$@"
