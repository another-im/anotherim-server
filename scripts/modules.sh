#!/bin/sh
# make modules: our own modules of one server, as files, for somebody who
# runs that server without us: laid out in OUT with a README. ejabberd's and
# Openfire's are compiled, so they are taken out of our image (IMAGE, fetched
# when it is not there); Prosody's are the folders of this tree. No package,
# and nobody tests them on another server than ours.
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
    list=$(ls "$here"/ejabberd/modules/*/src/*.erl | sed 's|.*/||; s/\.erl$//')
    from_image $(for m in $list; do echo "/opt/ejabberd-$v/lib/ejabberd-$v/ebin/$m.beam"; done)
    made="ejabberd $v on Erlang/OTP 28"
    where="beside ejabberd's own .beam files, in ProcessOne's package /opt/ejabberd-$v/lib/ejabberd-$v.0/ebin/.
Every file of a module: mod_apush.beam and mod_apush_muc.beam. Then name it under modules in
ejabberd.yml and restart; without the files ejabberd does not start with that name in it"
    options="ejabberd/ejabberd.yml and ejabberd/modules/" ;;
prosody)
    list=$(cd "$here/prosody/modules" && ls -d mod_*)
    for m in $list; do mkdir "$out/$m"; cp "$here/prosody/modules/$m"/*.lua "$out/$m/"; done
    made="Prosody 13 on Lua 5.4"
    where="in a folder of plugin_paths, such as /usr/local/lib/prosody/modules/. Then name them, without
mod_, in modules_enabled of the VirtualHost (mod_muc_captcha, mod_muc_sub, mod_muc_account_gone: of the rooms' component) and restart.
Each says in the log what it lacks. mod_guests, mod_registration and mod_muc_captcha read files of
mod_captcha_pow: keep its folder beside them"
    options="prosody/prosody.cfg.lua" ;;
openfire)
    from_image /opt/openfire/plugins/anotherim.jar /opt/openfire/plugins/privilege.jar
    cp "$here/openfire/modules/privilege/LICENSE" "$out/LICENSE.privilege"
    made="Openfire's main branch at $("$here/scripts/upstream.sh" version openfire openfire), on PostgreSQL"
    where="in Openfire's plugins/. Not beside the plugin pushnotification"
    options="openfire/modules/anotherim/README.md, openfire/modules/privilege/README.md" ;;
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

You are on your own: we run them in our images alone, and do not test or
support them anywhere else.
END
echo "$out: $(ls "$out" | tr '\n' ' ')"
