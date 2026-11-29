# main.tcl - the people directory's program, `people-directory`: the
# component/ directory appended to a copy of libtacky's dist/tackyd (the
# Makefile's directory-image, directory/Dockerfile), which runs this file
# from //zipfs:/main with every argument as $argv.
#
#   people-directory run ...      the people directory (directory.tcl)
#   people-directory import FILE.csv|- ...   a registry into its store
#   people-directory broker ...   the personal-code lookup (broker.tcl)
#
# ../README.md is how to run it, ../docs/directory-0.md the protocol.

lappend auto_path [file dirname [file normalize [info script]]]
package require people::directory

switch -- [lindex $argv 0] {
    run - import { exit [people::directory::main $argv] }
    broker {
        package require people::broker
        exit [people::broker::main [lrange $argv 1 end]]
    }
    default {
        package require people::broker
        puts stderr "$::people::directory::USAGE\n$::people::broker::USAGE"
        exit 2
    }
}
