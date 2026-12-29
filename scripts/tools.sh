#!/bin/sh
# The programs a host needs for what an operator runs: the Makefile's goals, scripts/, components/*/ and the import. All
# that these files call stand here and nowhere else, so that one that is missing is said at the start, in a line, and its
# absence is never taken for an answer (`cmp -s a b ||` would say that the two differ). docs/install.md names them by
# package; tests/tools.sh runs the scripts where nothing else is.
#
#   scripts/tools.sh                what is missing, in a line, or nothing (the Makefile, before anything else)
#   scripts/tools.sh list [import]  the list, or what the import needs besides
#   . "$here/scripts/tools.sh"      no_tool TOOL...: the same line for these (frame.sh, migrate/migrate.sh)
#
# Not here: the engine and compose, which are chosen (ENGINE, COMPOSE); dig, drill or host, one of which make check takes
# when it is there; what runs in a container; and bash, which the import and the tests begin with.
host_tools="awk base64 cat chgrp chmod chown cksum cp cut date dirname fold grep head id ls mkdir mktemp mv openssl
    paste printenv rm rmdir sed seq sh sleep sort stat tail timeout tr uniq xargs"
import_tools="basename cmp comm find ln mkfifo realpath sha1sum sha256sum tar wc"
no_tool() {
    _no=
    for _t; do command -v "$_t" >/dev/null 2>&1 || _no="$_no${_no:+ and no }$_t"; done
    [ -z "$_no" ] || echo "this host has no $_no, which these commands call. docs/install.md, \"What the host needs\", says what to install. Nothing was done"
}
case ${0##*/}:${1:-} in
    tools.sh:list) if [ "${2:-}" = import ]; then echo $import_tools; else echo $host_tools; fi ;;
    # (a tree that git brought is named by git: without it every release would be taken for no release)
    tools.sh:) _git=; [ ! -e "${0%/*}/../.git" ] || _git=git; no_tool $host_tools $_git ;;
esac
