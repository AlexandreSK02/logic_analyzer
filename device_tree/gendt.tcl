set root [file normalize [file join [file dirname [info script]] ".."]]

hsi::open_hw_design [lindex [glob [file join $root build *.xsa]] 0]
hsi::set_repo_path  [file join $root deps device-tree-xlnx]
hsi::create_sw_design device-tree -os device_tree -proc ps7_cortexa9_0
hsi::generate_target -dir [file join $root build dt]
