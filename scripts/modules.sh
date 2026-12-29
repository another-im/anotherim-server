#!/bin/sh
# make modules: our own modules of one server, as files, for somebody who
# runs that server without us: laid out in OUT with a README. Openfire's are
# compiled, so they are taken out of our image (IMAGE, fetched when it is not
# there); ejabberd's and Prosody's are the folders of this tree. No package.
# Those two are tested by themselves on their server's own release too
# (tests/ejabberd-alone.sh, tests/prosody-alone.sh); Openfire's on our image alone.
#
# Usage: scripts/modules.sh SERVER ENGINE IMAGE OUT
set -eu
server=$1 engine=$2 image=$3 out=$4
here=$(cd "$(dirname "$0")/.." && pwd)
[ ! -e "$out" ] || [ -z "$(ls -A "$out")" ] || { echo "make modules: $out is not empty" >&2; exit 1; }
mkdir -p "$out"
from_image() {  # from_image PATH...: files of the image into OUT
    c=$("$engine" create "$image")
    trap '"$engine" rm "$c" >/dev/null' EXIT
    for f; do "$engine" cp "$c:$f" "$out/" >/dev/null; done
}
case $server in
ejabberd)
    v=$("$here/scripts/upstream.sh" version ejabberd ejabberd)
    for d in "$here"/ejabberd/modules/mod_*; do
        m=${d##*/}
        mkdir "$out/$m"
        cp -R "$d/$m.spec" "$d"/*.md "$d/src" "$out/$m/"
        cp "$here/LICENSE" "$out/$m/COPYING"
    done
    made="ejabberd $v"
    where="in ~/.ejabberd-modules/sources/ of the user ejabberd runs as (in ProcessOne's container
/opt/ejabberd/.ejabberd-modules/sources/). ejabberd builds one itself: ejabberdctl module_install mod_apush.
Then name it under modules in ejabberd.yml, and ejabberdctl reload_config.
Each has a README.md: its options, what it needs, and what it does not do without our image"
    options="each module's README.md; how our image sets them: ejabberd/ejabberd.yml" ;;
prosody)
    list=$(cd "$here/prosody/modules" && ls -d mod_*)
    for m in $list; do mkdir "$out/$m"; cp "$here/prosody/modules/$m"/*.lua "$here/prosody/modules/$m/README.md" "$out/$m/"; done
    made="Prosody 13.0 on Lua 5.4 or 5.3"
    where="in a folder of plugin_paths, such as /usr/local/lib/prosody/modules/. Then name them, without
mod_, in modules_enabled of the VirtualHost (mod_muc_captcha, mod_muc_sub, mod_muc_account_gone: of the rooms' component) and restart.
Each has a README.md: its options, what it needs, and it says in the log what it lacks"
    options="each module's README.md; how our image sets them: prosody/prosody.cfg.lua" ;;
openfire)
    from_image /opt/openfire/plugins/anotherim.jar /opt/openfire/plugins/devicepush.jar /opt/openfire/plugins/privilege.jar
    cp "$here/openfire/modules/privilege/LICENSE" "$out/LICENSE.privilege"
    made="Openfire's main branch at $("$here/scripts/upstream.sh" version openfire openfire), on PostgreSQL"
    where="in Openfire's plugins/. devicepush.jar is for Openfire 5.1.2 and later, on any database, and is not run beside
the plugin pushnotification"
    options="the README.md of each in openfire/modules/" ;;
*) echo "make modules: SERVER is ejabberd, prosody or openfire" >&2; exit 1 ;;
esac
cp "$here/LICENSE" "$out/LICENSE"
cat > "$out/README" <<END
Modules of anotherim-server for $server
https://dev.another.im/another-im/anotherim-server

Made for: $made. For no other version.
Where they go: $where.
Options: $options in the repository.
Licence: LICENSE$([ "$server" != openfire ] || echo "; privilege.jar is under the GPL 3.0, LICENSE.privilege").

$([ "$server" != openfire ] && echo "Each is tested by itself on $server as its authors release it. We run them in our image alone, and give
no support elsewhere." || echo "You are on your own: we run them in our images alone, and do not test or
support them anywhere else.")
END
echo "$out: $(ls "$out" | tr '\n' ' ')"
