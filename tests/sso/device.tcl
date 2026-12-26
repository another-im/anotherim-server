# Our own client library (libtacky, a built checkout at /src) signed in to
# an account of one sign-on, for tests/sso.sh: JID by the password PW, the
# server found as DOMAIN on port 5222, its certificate by /ca.crt.
#
#   tclsh9.0 device.tcl JID SECONDS
#
# Prints `connected`, then each change of the connection for SECONDS.
lassign $argv acc seconds
lassign [split $acc @] user domain
lappend auto_path /src/tacky {*}[lsort [glob -nocomplain -type d /src/_build/ext/*]] /src/tests/client /src/tests/driver
package require tacky::driver
package require tacky::mockmedia
tacky_init -transient 0 -config-dir /tmp/d -data-dir /tmp/d/data -cache-dir /tmp/d/cache -tls-ca /ca.crt -connect-host $domain \
    -media-backend remote -device-name "rig" -client-name "sso rig"
mockmedia::reset
::tacky::media open mock
set was ""
proc state {args} {
    set d [lindex $args 0]
    set now [string trim "[dict get $d -state] [dict getdef $d -reason {}] [dict getdef $d -error {}]"]
    if {$now ne $::was} { puts $now; flush stdout; set ::was $now }
}
tacky listen conn <State> -acc $acc state
tacky account add -acc $acc -password $env(PW) -username $user -domain $domain
tacky account enable -acc $acc
after [expr {int($seconds * 1000)}] {set done 1}
vwait done
