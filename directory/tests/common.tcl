# common.tcl - what every unit suite runs in (run.tcl starts one
# interpreter per suite as `tclsh9.0 common.tcl SUITE`): a built libtacky
# checkout on auto_path (DIRECTORY_LIBTACKY: its tacky/, its extensions
# under _build/ext and tests/client's fakepeer), ../component, tcltest.

set ::SUITE [file normalize [lindex $argv 0]]
set ::argv {}
set ::argc 0
set ::ROOT [file normalize [file join [file dirname [info script]] ..]]
if {![info exists ::env(DIRECTORY_LIBTACKY)] || $::env(DIRECTORY_LIBTACKY) eq ""} {
    puts stderr "DIRECTORY_LIBTACKY must name a built libtacky checkout"
    exit 2
}
set ::LT [file normalize $::env(DIRECTORY_LIBTACKY)]
lappend auto_path [file join $::LT tacky] {*}[lsort [glob -nocomplain -type d [file join $::LT _build ext *]]] \
    [file join $::LT tests client] [file join $::ROOT component]
foreach {pkg file} {tacky::fakepeer fakepeer.tcl tacky::testwait wait.tcl} {
    package ifneeded $pkg 0.1 [list source [file join $::LT tests client $file]]
}
fconfigure stdout -encoding utf-8
fconfigure stderr -encoding utf-8

package require tcltest
namespace import ::tcltest::*
set ::TMP [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] directory-test-[pid]-[clock microseconds]]
file mkdir $::TMP
::tcltest::configure -tmpdir $::TMP
if {[info exists ::env(DIRECTORY_VERBOSE)] && $::env(DIRECTORY_VERBOSE)} {
    ::tcltest::configure -verbose {error}
}

source $::SUITE
set done [lmap k {Total Passed Failed Skipped} { set ::tcltest::numTests($k) }]
::tcltest::cleanupTests 1
puts "@@DONE $done"
catch {file delete -force $::TMP}
exit 0
