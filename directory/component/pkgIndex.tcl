# The component's two packages, for main.tcl and the suites (directory/tests),
# which put this directory on auto_path beside libtacky's tacky/.
package ifneeded people::directory 0.1 [list source [file join $dir directory.tcl]]
package ifneeded people::broker 0.1 [list source [file join $dir broker.tcl]]
