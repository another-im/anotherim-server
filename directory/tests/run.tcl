# run.tcl - the people directory's unit suites (test_*.tcl beside this
# file), one interpreter per suite, in libtacky's build image (make
# directory-test):
#
#   tclsh9.0 directory/tests/run.tcl ?-v? ?test_x.tcl ..?
#
# Each suite runs as `tclsh9.0 common.tcl SUITE`: common.tcl puts a built
# libtacky checkout's tacky/, its extensions (_build/ext/*) and its test
# helpers (tests/client: fakepeer) on auto_path, with ../component, loads
# tcltest, then sources the suite. The checkout is DIRECTORY_LIBTACKY
# (the Makefile's LIBTACKY). A suite's totals come back as its @@DONE
# line; -v passes tcltest's `-verbose e`. The exit status is 1 when
# anything failed or did not load. integration/ holds a suite for
# libtacky's rigs (its header says how it runs), not run here.

set here [file normalize [file dirname [info script]]]
set verbose 0
set names {}
foreach a $argv {
    if {$a eq "-v"} { set verbose 1 } else { lappend names $a }
}
set suites [lsort [glob -nocomplain -directory $here test_*.tcl]]
if {[llength $names]} {
    set suites [lmap s $suites { expr {[file tail $s] in $names ? $s : [continue]} }]
    if {![llength $suites]} { puts stderr "no such suite: $names"; exit 2 }
}
set total 0; set passed 0; set failed 0; set skipped 0; set broken {}
foreach s $suites {
    set t0 [clock milliseconds]
    set env(DIRECTORY_VERBOSE) $verbose
    if {[catch {exec [info nameofexecutable] [file join $here common.tcl] $s 2>@1} out]} {
        # a non-zero exit: the output is still the suite's
    }
    set done ""
    foreach line [split $out \n] {
        if {[string match @@DONE* $line]} { set done [lrange $line 1 end]; continue }
        if {$verbose || ![string match @@* $line]} { puts $line }
    }
    set ms [expr {[clock milliseconds] - $t0}]
    if {$done eq ""} {
        puts "[file tail $s]: did not finish ($ms ms)"
        lappend broken [file tail $s]
        continue
    }
    lassign $done t p f k
    incr total $t; incr passed $p; incr failed $f; incr skipped $k
    puts [format "%-28s %4d passed %3d failed %3d skipped  %6d ms" [file tail $s] $p $f $k $ms]
}
puts "total $total, passed $passed, failed $failed, skipped $skipped[expr {[llength $broken] ? ", not finished: $broken" : ""}]"
exit [expr {$failed || [llength $broken] ? 1 : 0}]
