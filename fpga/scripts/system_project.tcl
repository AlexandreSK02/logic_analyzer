source [file join [file dirname [info script]] "adi_env.tcl"]

set vivado_dir [file join $fpga_dir "vivado"]
file delete -force $vivado_dir
file mkdir $vivado_dir

create_project $project_name $vivado_dir -part $fpga_part -force
if {$board_part ne ""} {
  set_property board_part $board_part [current_project]
}
set_property source_mgmt_mode All [current_project]

# --- IP repositories: автоопределение по наличию component.xml
set ip_candidates [list \
  [file join $fpga_dir "ip"] \
  [file join $ad_hdl_dir "deps" "vivado-library"] ]

set ip_repos {}
foreach repo $ip_candidates {
  if {[file isdirectory $repo]} {
    set found [glob -nocomplain -directory $repo -types f "*/component.xml"]
    if {[llength $found] == 0} {
      set found [glob -nocomplain -directory $repo -types f "*/*/component.xml"]
    }
    if {[llength $found] > 0} {
      lappend ip_repos $repo
      puts "INFO: IP repo: $repo ([llength $found] IP)"
    }
  }
}
if {[llength $ip_repos] > 0} {
  set_property ip_repo_paths $ip_repos [current_fileset]
  update_ip_catalog -rebuild
} else {
  puts "INFO: внешние IP-репозитории не используются"
}

# --- HDL
set hdl_files [concat \
  [glob -nocomplain [file join $fpga_dir "src" "*.v"]] \
  [glob -nocomplain [file join $fpga_dir "src" "*.sv"]] \
  [glob -nocomplain [file join $fpga_dir "src" "*.vh"]] \
  [glob -nocomplain [file join $fpga_dir "src" "*.svh"]] \
  [glob -nocomplain [file join $fpga_dir "src" "*.vhd"]] ]

if {[llength $hdl_files] > 0} {
  puts "INFO: HDL files: [llength $hdl_files]"
  add_files -norecurse -fileset sources_1 $hdl_files
} else {
  puts "INFO: рукописный HDL отсутствует, top берётся из BD wrapper"
}

# --- XDC
set xdc_files [glob -nocomplain [file join $fpga_dir "constraints" "*.xdc"]]
if {[llength $xdc_files] == 0} {
  return -code error "ERROR: в [file join $fpga_dir constraints] нет ни одного .xdc"
}
puts "INFO: XDC files: [llength $xdc_files]"
add_files -norecurse -fileset constrs_1 $xdc_files

# --- Block design
set bd_script [file join $fpga_dir "scripts" "system_bd.tcl"]
if {![file exists $bd_script]} {
  return -code error "ERROR: не найден $bd_script"
}
source $bd_script

set bd_file [get_files "${bd_name}.bd"]
if {$bd_file eq ""} {
  return -code error "ERROR: block design '$bd_name' не создан"
}

save_bd_design
validate_bd_design
generate_target all $bd_file

# OOC-раны для IP внутри BD
set bd_runs [create_ip_run -force $bd_file]
if {[llength $bd_runs] > 0} {
  launch_runs $bd_runs -jobs $num_jobs
  foreach r $bd_runs { wait_on_run $r }
}

make_wrapper -files $bd_file -top -import
set_property top $top_module [current_fileset]
update_compile_order -fileset sources_1
if {[get_property top [current_fileset]] ne $top_module} {
  return -code error "ERROR: top не установлен в $top_module"
}

# --- Synth / Impl
launch_runs synth_1 -jobs $num_jobs
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
  return -code error "ERROR: synthesis failed, лог: $vivado_dir/${project_name}.runs/synth_1/runme.log"
}

launch_runs impl_1 -to_step write_bitstream -jobs $num_jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
  return -code error "ERROR: implementation failed, лог: $vivado_dir/${project_name}.runs/impl_1/runme.log"
}

open_run impl_1
set wns [get_property SLACK [get_timing_paths -delay_type min_max]]
puts "INFO: WNS = $wns ns"
if {$wns < 0} { puts "WARNING: timing not met (WNS = $wns ns)" }

# --- Экспорт
set xsa_out [file join $build_dir "${top_module}.xsa"]
write_hw_platform -fixed -include_bit -force $xsa_out
puts "INFO: XSA -> $xsa_out"

set impl_dir [get_property DIRECTORY [get_runs impl_1]]
set bit_src  [lindex [glob -nocomplain [file join $impl_dir "*.bit"]] 0]
if {$bit_src eq ""} {
  return -code error "ERROR: битстрим не найден в $impl_dir"
}
file copy -force $bit_src [file join $build_dir "${top_module}.bit"]
puts "INFO: BIT -> [file join $build_dir ${top_module}.bit]"

close_project
puts "INFO: HW build OK"


